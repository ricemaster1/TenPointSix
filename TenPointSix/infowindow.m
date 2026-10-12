#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "growbox.h"
#import "infowindow.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: the body of Finder's Get Info window as SL drew it — Lucida Grande, SL's disclosure triangles (with their
// tween frames), separators, the selected section's bar, the Spotlight Comments box up top, the Label row, SL checkboxes,
// SL's value formats (POSIX Where, full dates, "… on disk (… bytes)"). Art: SL CoreUI ArtFile + VM pixels.

static void iw_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static BOOL iw_window(NSWindow *w) {
    static Class c;
    if (!c) c = objc_getClass("TInfoWindow");
    return c && [w isKindOfClass:c];
}
static BOOL iw_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static NSColor *iw_gray(int v) { return [NSColor colorWithSRGBRed:v / 255.0 green:v / 255.0 blue:v / 255.0 alpha:1]; }
static void iw_walk(NSView *v, void (^b)(NSView *)) { b(v); for (NSView *s in v.subviews) iw_walk(s, b); }
static void iw_art(NSString *name, NSRect r, CGFloat alpha) {
    [[TPSCarousel pixelArt:name] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:alpha respectFlipped:YES
                                      hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
static BOOL iw_active(NSWindow *w) { return NSApp.isActive && w.isKeyWindow; }

static NSURL *iw_url(NSWindow *w) {
    SEL s = NSSelectorFromString(@"_restorableStateRepresentedURL");
    id u = [w respondsToSelector:s] ? ((id (*)(id, SEL))objc_msgSend)(w, s) : w.representedURL;
    return [u isKindOfClass:NSURL.class] && [u isFileURL] ? u : nil;
}

// ---- disclosure buttons and checkboxes ----

static BOOL iw_disclosure(NSButtonCell *c) { return c.bezelStyle == NSBezelStyleDisclosure && c.title.length == 0; }
static BOOL iw_checkbox(NSButtonCell *c) {
    return [c respondsToSelector:@selector(_buttonType)] && ((unsigned long long (*)(id, SEL))objc_msgSend)(c, @selector(_buttonType)) == NSButtonTypeSwitch;
}
static BOOL iw_selected_header(NSView *button) { return button.window.firstResponder == button; }

// SL turns its triangle through three tween frames
static const double kTween = 0.035;
static char kAnimKey, kLastKey;
static NSString *iw_triangle(NSButtonCell *c, NSView *v) {
    BOOL open = c.state == NSControlStateValueOn;
    NSNumber *last = objc_getAssociatedObject(v, &kLastKey);
    if (last && last.boolValue != open) {
        objc_setAssociatedObject(v, &kAnimKey, @(CACurrentMediaTime()), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [NSTimer scheduledTimerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *t) {
            NSNumber *s = objc_getAssociatedObject(v, &kAnimKey);
            if (!s || CACurrentMediaTime() - s.doubleValue > 4 * kTween) { [t invalidate]; objc_setAssociatedObject(v, &kAnimKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            [v setNeedsDisplay:YES];
        }];
    }
    objc_setAssociatedObject(v, &kLastKey, @(open), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSString *frame = open ? @"open" : @"close";
    NSNumber *start = objc_getAssociatedObject(v, &kAnimKey);
    if (start) {
        int k = (int)((CACurrentMediaTime() - start.doubleValue) / kTween);     // 0..3 → tween frames, then the end state
        if (k < 3) frame = [NSString stringWithFormat:@"tween%d", open ? k + 1 : 3 - k];
    }
    BOOL white = iw_selected_header(v);
    NSString *art = [@"disclosure-" stringByAppendingString:frame];
    if (c.isHighlighted) art = [frame hasPrefix:@"tween"] ? [NSString stringWithFormat:@"disclosure-pressed-%@", frame] : [art stringByAppendingString:@"-pressed"];
    return white ? [art stringByAppendingString:@"-white"] : art;
}

static NSString *iw_checkbox_art(NSButtonCell *c, NSView *v) {
    NSString *st = c.state == NSControlStateValueOn ? @"onchecked" : c.state == NSControlStateValueMixed ? @"mixed" : @"off";
    if (!c.isEnabled) return [@"checkbox-clear-disabled-" stringByAppendingString:st];
    if (c.isHighlighted) return c.state == NSControlStateValueOff ? @"checkbox-clear-off-pressed" : [NSString stringWithFormat:@"checkbox-blue-%@-pressed", st];
    if (iw_active(v.window)) return c.state == NSControlStateValueOff ? @"checkbox-active-clear-off" : [@"checkbox-active-blue-" stringByAppendingString:st];
    return [@"checkbox-clear-inactive-" stringByAppendingString:st];
}

static NSFont *iw_lucida(CGFloat size, BOOL bold) { return [NSFont fontWithName:bold ? @"LucidaGrande-Bold" : @"LucidaGrande" size:size]; }

// SL's own bezels on the Info window's push buttons (Change All…) and pop-ups (Open with): 1 push, 2 pop-up, 3 a sharing
// row's privilege pop-up (SL's ⬍ before the title)
static int iw_sl_bezel(NSButtonCell *c, NSView *v) {
    if (!iw_window(v.window)) return 0;
    if (iw_is(v, "TPrivsPopUpButton")) return 3;
    if (c.bezelStyle != NSBezelStyleRounded || iw_checkbox(c)) return 0;
    if ([c isKindOfClass:NSPopUpButtonCell.class]) return ((NSPopUpButtonCell *)c).pullsDown ? 0 : 2;
    return 1;
}
static BOOL iw_cell_drawn(NSButtonCell *c, NSView *v) { return iw_window(v.window) && (iw_disclosure(c) || iw_checkbox(c) || iw_sl_bezel(c, v)); }
// a 3-slice of SL art (left | 1-px fill | right) across r
static void iw_three(NSString *name, NSRect r, CGFloat left, CGFloat right) {
    NSImage *img = [TPSCarousel pixelArt:name];
    if (!img) return;
    CGFloat W = img.size.width, H = img.size.height;
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(NSMinX(r), NSMinY(r), left, H) fromRect:NSMakeRect(0, 0, left, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMinX(r) + left, NSMinY(r), NSWidth(r) - left - right, H) fromRect:NSMakeRect(left, 0, 1, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMaxX(r) - right, NSMinY(r), right, H) fromRect:NSMakeRect(W - right, 0, right, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
}
static BOOL iw_sl_draw_bezel(NSButtonCell *c, NSRect f, NSView *v) {
    switch (iw_sl_bezel(c, v)) {
        case 1: iw_three(@"infopush", NSMakeRect(NSMinX(f) + 4, NSMinY(f) + floor((NSHeight(f) - 21) / 2), NSWidth(f) - 7, 21), 10, 12); return YES;   // the pill 87 of 97
        case 2: iw_three(iw_active(v.window) ? @"infopopup-active" : @"infopopup-inactive", NSMakeRect(NSMinX(f) + 2, NSMinY(f) + floor((NSHeight(f) - 23) / 2), NSWidth(f) - 2, 23), 7, 26); return YES;
        case 3: {
            for (NSView *s in v.subviews) if (iw_is(s, "NSPopUpIndicatorView") && s.alphaValue > 0) s.alphaValue = 0;   // Sequoia's chevron
            iw_art(@"privs-arrows", NSMakeRect(NSMinX(f) + 2, NSMinY(f) + floor((NSHeight(f) - 11) / 2), 5, 11), c.isEnabled ? 1 : 0.5);
            return YES;
        }
    }
    return NO;
}

@interface TPS_NSButtonCell_info : NSButtonCell @end
@implementation TPS_NSButtonCell_info
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return iw_window(self.controlView.window) ? YES : ZKOrig(BOOL); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }   // the cell draws it all
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v { if (!iw_sl_draw_bezel(self, f, v)) ZKOrig(void, f, v); }
- (NSRect)drawTitle:(NSAttributedString *)title withFrame:(NSRect)f inView:(NSView *)v {   // Change All…: SL's Lucida 11 centred on the pill, caps 6
    NSView *cv = self.controlView ?: v;                                                         // under its top; grey disabled; never underlined
    if (iw_sl_bezel(self, cv) != 1) return ZKOrig(NSRect, title, f, v);
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: self.isEnabled ? NSColor.blackColor : iw_gray(129)};
    NSRect b = cv.bounds; CGFloat w = ceil([title.string sizeWithAttributes:at].width);
    CGFloat pillTop = NSMinY(b) + floor((NSHeight(b) - 21) / 2) + 1, base = pillTop + 5 + font.capHeight;
    NSPoint p = NSMakePoint(round(NSMinX(b) + 4 + (NSWidth(b) - 7 - w) / 2), cv.isFlipped ? base - font.ascender : NSMaxY(b) - base + font.descender);
    [title.string drawAtPoint:p withAttributes:at];
    return NSMakeRect(p.x, p.y, w, font.ascender - font.descender);
}
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!iw_window(v.window)) return ZKOrig(void, f, v);
    if (iw_disclosure(self)) {
        NSRect a = NSMakeRect(NSMinX(f) + floor((NSWidth(f) - 13) / 2), NSMinY(f) + floor((NSHeight(f) - 13) / 2), 13, 13);
        return iw_art(iw_triangle(self, v), a, 1);
    }
    if (iw_checkbox(self)) {
        NSRect a = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 16) / 2), 14, 16);
        iw_art(iw_checkbox_art(self, v), a, 1);
        NSFont *font = iw_lucida(11, NO);
        CGFloat base = NSMinY(a) + 3 + font.capHeight;      // SL: cap top 3 pt under the art's top (buttons are flipped)
        NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: self.isEnabled ? NSColor.blackColor : iw_gray(130)};
        [self.title drawWithRect:NSMakeRect(NSMinX(a) + 18, base - font.ascender, NSMaxX(f) - NSMinX(a) - 18, font.ascender - font.descender)
                         options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine attributes:at context:nil];
        return;
    }
    ZKOrig(void, f, v);
}
@end

@interface TPS_NSButton_info : NSButton @end
@implementation TPS_NSButton_info
- (BOOL)wantsUpdateLayer { return [self.cell isKindOfClass:NSButtonCell.class] && iw_cell_drawn(self.cell, self) ? NO : ZKOrig(BOOL); }
@end

@interface TPS_NSPopUpButtonCell_info : NSPopUpButtonCell @end
@implementation TPS_NSPopUpButtonCell_info
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v { if (!iw_sl_draw_bezel(self, f, v)) ZKOrig(void, f, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {             // a privilege: borderless (no bezel pass), so SL's ⬍ goes in here
    if (iw_sl_bezel(self, v) != 3) return ZKOrig(void, f, v);
    if (self.arrowPosition != NSPopUpNoArrow) self.arrowPosition = NSPopUpNoArrow;
    iw_sl_draw_bezel(self, f, v);
    [self drawInteriorWithFrame:f inView:v];
}
- (NSRect)titleRectForBounds:(NSRect)b {                         // a privilege's title 11 in (SL's ⬍ before it)
    NSRect r = ZKOrig(NSRect, b);
    if (iw_sl_bezel(self, self.controlView) == 3) { CGFloat x = NSMinX(b) + 11; r.size.width = MAX(0, NSMaxX(b) - x); r.origin.x = x; }
    return r;
}
@end

// ---- Name & Extension: SL's square bezel (VM pixels, a 2/1/2 x 3/1/2 nine-slice) ----
static BOOL iw_name_field(NSView *v) { return iw_is(v, "TEditTextField") && iw_window(v.window); }
@interface TPS_NSTextFieldCell_info : NSTextFieldCell @end
@implementation TPS_NSTextFieldCell_info
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!iw_name_field(v)) return ZKOrig(void, f, v);
    NSImage *img = [TPSCarousel pixelArt:@"infofield"];
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    CGFloat cw[3] = {2, 1, 2}, rh[3] = {3, 1, 2}, xs[3] = {0, 2, 3}, ys[3] = {0, 3, 4};
    CGFloat dx[3] = {NSMinX(f), NSMinX(f) + 2, NSMaxX(f) - 2}, dw[3] = {2, NSWidth(f) - 4, 2};
    CGFloat dy[3] = {NSMinY(f), NSMinY(f) + 3, NSMaxY(f) - 2}, dh[3] = {3, NSHeight(f) - 5, 2};
    if (!v.isFlipped) { dy[0] = NSMaxY(f) - 3; dy[1] = NSMinY(f) + 2; dy[2] = NSMinY(f); }
    for (int r = 0; r < 3; r++) for (int k = 0; k < 3; k++)              // source rows top-down in the image (respectFlipped handles the view)
        [img drawInRect:NSMakeRect(dx[k], dy[r], dw[k], dh[r]) fromRect:NSMakeRect(xs[k], 6 - ys[r] - rh[r], cw[k], rh[r]) operation:NSCompositingOperationCopy
               fraction:1 respectFlipped:YES hints:nn];
    [self drawInteriorWithFrame:f inView:v];
}
@end
@interface TPS_TEditTextField_info : NSTextField @end
@implementation TPS_TEditTextField_info
- (BOOL)wantsUpdateLayer { return iw_name_field(self) ? NO : ZKOrig(BOOL); }
@end

// ---- the sharing table's header: SL's 17-pt cells, titles centred in Lucida 11 ----
static BOOL iw_privs_header(NSTableHeaderView *h) { return [NSStringFromClass([h.tableView.delegate class]) hasPrefix:@"TPrivs"]; }
@interface TPS_NSTableHeaderView_info : NSTableHeaderView @end
@implementation TPS_NSTableHeaderView_info
- (void)setFrameSize:(NSSize)sz { if (iw_privs_header(self)) sz.height = 17; ZKOrig(void, sz); }
- (void)setFrame:(NSRect)f { if (iw_privs_header(self)) f.size.height = 17; ZKOrig(void, f); }
- (double)_defaultHeight { return iw_privs_header(self) ? 17 : ZKOrig(double); }          // where AppKit takes its 28 from
@end
@interface TPS_NSTableView_info : NSTableView @end
@implementation TPS_NSTableView_info
- (void)tile {                                                   // the header was made before Finder set the delegate: size it now
    ZKOrig(void);
    NSTableHeaderView *h = self.headerView;
    if (h && iw_privs_header(h) && NSHeight(h.frame) != 17) { [h setFrameSize:NSMakeSize(NSWidth(h.frame), 17)]; [self.enclosingScrollView tile]; }
}
@end
@interface TPS_NSTableHeaderCell_info : NSTableHeaderCell @end
@implementation TPS_NSTableHeaderCell_info
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (![v isKindOfClass:NSTableHeaderView.class] || !iw_privs_header((NSTableHeaderView *)v)) return ZKOrig(void, f, v);
    [TPSCarousel drawHeaderCell:NSMakeRect(NSMinX(f), v.isFlipped ? NSMinY(f) : NSMaxY(f) - 17, NSWidth(f), 17) piece:@"clear" arrow:nil];
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.blackColor};
    CGFloat w = ceil([self.stringValue sizeWithAttributes:at].width), base = 12.5;     // SL: the baseline 12.5 under the header's top line
    NSPoint p = NSMakePoint(round(NSMidX(f) - w / 2), v.isFlipped ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender);
    [self.stringValue drawAtPoint:p withAttributes:at];
}
@end

// ---- + / − / gear: SL's small square bevel buttons (VM pixels: + and − share a border, the gear 8 pt further on) ----
static BOOL iw_privs_buttons(NSView *control) { return iw_is(control, "TSegmentedControl") && iw_window(control.window); }
static NSArray<NSView *> *iw_segments(NSView *control) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSView *v in control.subviews) if (iw_is(v, "NSSegmentItemView")) [a addObject:v];
    [a sortUsingComparator:^NSComparisonResult(NSView *x, NSView *y) { return [@(NSMinX(x.frame)) compare:@(NSMinX(y.frame))]; }];
    return a;
}
static BOOL iw_bool(id o, NSString *k) { @try { return [[o valueForKey:k] boolValue]; } @catch (__unused NSException *e) { return NO; } }
@interface TPS_NSSegmentItemBezelView_info : NSView @end
@implementation TPS_NSSegmentItemBezelView_info
- (BOOL)wantsUpdateLayer { return iw_privs_buttons(self.superview.superview) ? NO : ZKOrig(BOOL); }
- (void)drawRect:(NSRect)r {
    NSView *item = self.superview, *control = item.superview;
    if (!iw_privs_buttons(control)) return ZKOrig(void, r);
    NSUInteger i = [iw_segments(control) indexOfObjectIdenticalTo:item];
    for (NSView *v in item.subviews) if (iw_is(v, "NSSegmentItemImageView") && v.alphaValue > 0) v.alphaValue = 0;
    BOOL en = iw_bool(item, @"enabled"), hi = iw_bool(item, @"highlighted");
    NSString *art = i == 0 ? (en ? @"privs-plus" : @"privs-plus-disabled") : i == 1 ? (en ? @"privs-minus" : @"privs-minus-disabled") : @"privs-gear";
    CGFloat w = i == 2 ? 33 : 18, x = i == 1 ? -1 : i == 2 ? NSWidth(self.bounds) - 33 : 0;   // − shares +'s border; the gear right-aligned (SL's 8-pt gap)
    NSRect a = NSMakeRect(x, floor((NSHeight(self.bounds) - 17) / 2), w, 17);
    iw_art(art, a, 1);
    if (hi) { [[NSColor colorWithWhite:0 alpha:0.18] set]; NSRectFillUsingOperation(NSInsetRect(a, 1, 1), NSCompositingOperationSourceAtop); }
}
@end
@interface TPS_TSegmentedControl_info : NSSegmentedControl @end
@implementation TPS_TSegmentedControl_info
- (void)layout {                                                 // SL's widths: 18 / 17 / 8 + 33 (AppKit pads explicit widths: correct by what it laid out)
    ZKOrig(void);
    if (!iw_privs_buttons(self) || self.segmentCount != 3) return;
    static char kTries;
    NSInteger tries = [objc_getAssociatedObject(self, &kTries) integerValue];
    NSArray<NSView *> *segs = iw_segments(self);
    if (tries >= 4 || segs.count != 3) return;
    if (self.segmentDistribution != NSSegmentDistributionFit) self.segmentDistribution = NSSegmentDistributionFit;
    CGFloat want[3] = {18, 17, 41}; BOOL changed = NO;
    for (NSInteger k = 0; k < 3; k++) {
        CGFloat have = NSWidth(segs[k].frame), cur = [self widthForSegment:k];
        if (have > 0 && have != want[k]) { [self setWidth:(cur > 0 ? cur : have - 5) + want[k] - have forSegment:k]; changed = YES; }
    }
    if (changed) { objc_setAssociatedObject(self, &kTries, @(tries + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC); [self invalidateIntrinsicContentSize]; }
}
@end

// SL's section headers take the focus on click (the blue bar), with or without full keyboard access
@interface TPS_TButton_info : NSButton @end
@implementation TPS_TButton_info
- (BOOL)acceptsFirstResponder { return iw_window(self.window) && iw_disclosure(self.cell) ? YES : ZKOrig(BOOL); }
- (BOOL)canBecomeKeyView { return iw_window(self.window) && iw_disclosure(self.cell) ? YES : ZKOrig(BOOL); }
@end

// ---- the Label row ----

static const int kLabelOrder[8] = {0, 6, 7, 5, 2, 4, 3, 1};      // SL's picker: none, red, orange, yellow, green, blue, purple, gray
static NSString *const kLabelArt[8] = {nil, @"label-red", @"label-orange", @"label-yellow", @"label-green", @"label-blue", @"label-purple", @"label-gray"};

@interface TPSLabelPicker : NSView
@property (nonatomic) int label;     // Finder label number (0 none … 7)
@end
@implementation TPSLabelPicker
- (BOOL)isFlipped { return YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(26 + 18 * 6 + 15, 18); }
- (void)refresh {
    NSURL *u = iw_url(self.window);
    if (self.superview.hidden != !u) self.superview.hidden = !u;     // one item only (SL hides it for multiple)
    if (!u) return;
    [u removeCachedResourceValueForKey:NSURLLabelNumberKey];
    NSNumber *n = nil;
    [u getResourceValue:&n forKey:NSURLLabelNumberKey error:nil];
    if (n.intValue != self.label) { self.label = n.intValue; self.needsDisplay = YES; }
}
- (int)slot { for (int i = 0; i < 8; i++) if (kLabelOrder[i] == self.label) return i; return 0; }
- (void)drawRect:(NSRect)r {
    int sel = self.slot;
    iw_art(sel == 0 ? @"label-none-selected" : @"label-none", NSMakeRect(0, 0, 19, 18), 1);
    for (int i = 1; i < 8; i++) {
        CGFloat x = 26 + 18 * (i - 1);
        if (i == sel) iw_art(@"label-frame", NSMakeRect(x - 4, 0, 19, 18), 1);
        iw_art(kLabelArt[i], NSMakeRect(x, 3, 12, 12), 1);
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    int i = p.x < 22 ? 0 : (int)((p.x - 22) / 18) + 1;
    NSURL *u = iw_url(self.window);
    if (i < 0 || i > 7 || !u) return;
    NSError *err = nil;
    if (![u setResourceValue:@(kLabelOrder[i]) forKey:NSURLLabelNumberKey error:&err]) iw_log([NSString stringWithFormat:@"info: label set failed %@", err]);
    [self refresh];
}
@end

// ---- the body ----

static char kStyledKey, kFocusedKey;

static NSView *iw_section(NSStackView *stack, const char *vc) {
    for (NSView *v in stack.arrangedSubviews) if (iw_is(v.nextResponder, vc)) return v;
    return nil;
}
static NSButton *iw_header_button(NSView *section) {
    for (NSView *v in section.subviews) if ([v isKindOfClass:NSButton.class] && iw_disclosure(((NSButton *)v).cell)) return (NSButton *)v;
    return nil;
}
static NSTextField *iw_header_label(NSButton *b) {
    NSTextField *best = nil;
    for (NSView *v in b.superview.subviews)
        if ([v isKindOfClass:NSTextField.class] && NSMinX(v.frame) >= NSMinX(b.frame) && fabs(NSMidY(v.frame) - NSMidY(b.frame)) < 8) best = (NSTextField *)v;
    return best;
}

static NSString *iw_date(NSDate *d, BOOL header) {
    static NSDateFormatter *full, *medium, *time;
    if (!full) {
        full = [NSDateFormatter new]; full.dateStyle = NSDateFormatterFullStyle;
        medium = [NSDateFormatter new]; medium.dateStyle = NSDateFormatterMediumStyle;
        time = [NSDateFormatter new]; time.timeStyle = NSDateFormatterShortStyle;
    }
    NSString *s = [NSString stringWithFormat:@"%@ %@", [header ? medium : full stringFromDate:d], [time stringFromDate:d]];
    return [s stringByReplacingOccurrencesOfString:@"\u202F" withString:@" "];
}

static BOOL iw_in_moreinfo(NSView *v) {
    for (; v; v = v.superview) if (iw_is(v.nextResponder, "TInfoWindowMoreInfoViewController")) return YES;
    return NO;
}
static BOOL iw_in_header(NSView *v) {
    for (; v; v = v.superview) if (iw_is(v.nextResponder, "TInfoWindowSimpleHeaderViewController")) return YES;
    return NO;
}

// SL's date format; long dates wrap onto a second line instead of truncating (header excepted)
static void iw_date_apply(NSTextField *t) {
    static BOOL busy;
    NSDate *d = [t valueForKey:@"date"];
    if (busy || ![d isKindOfClass:NSDate.class] || !iw_window(t.window)) return;
    busy = YES;
    BOOL header = iw_in_header(t);
    NSString *s = iw_date(d, header);
    if (iw_in_moreinfo(t) && ([NSCalendar.currentCalendar isDateInToday:d] || [NSCalendar.currentCalendar isDateInYesterday:d])) {   // SL: "Yesterday 8:36 PM"
        static NSDateFormatter *hm;
        if (!hm) { hm = [NSDateFormatter new]; hm.timeStyle = NSDateFormatterShortStyle; }
        s = [[NSString stringWithFormat:@"%@ %@", [NSCalendar.currentCalendar isDateInToday:d] ? @"Today" : @"Yesterday", [hm stringFromDate:d]]
             stringByReplacingOccurrencesOfString:@"\u202F" withString:@" "];
    }
    BOOL changed = ![t.stringValue isEqualToString:s];
    if (changed) t.stringValue = s;
    if (!header && !t.cell.wraps) {
        t.cell.wraps = YES; t.cell.scrollable = NO;
        t.lineBreakMode = NSLineBreakByWordWrapping; t.usesSingleLineMode = NO; t.maximumNumberOfLines = 0;
        changed = YES;
    }
    if (changed) [t invalidateIntrinsicContentSize];
    busy = NO;
}

// SL value formats
static void iw_values(NSView *root, NSView *header, NSWindow *w) {
    static NSRegularExpression *size;
    if (!size) size = [NSRegularExpression regularExpressionWithPattern:@"^(.+) bytes \\((.+) on disk\\)$" options:0 error:nil];
    iw_walk(root, ^(NSView *v) {
        if (![v isKindOfClass:NSTextField.class]) return;
        NSTextField *t = (NSTextField *)v;
        if (iw_is(t, "TDateTextField")) return iw_date_apply(t);
        NSString *s = t.stringValue;
        NSTextCheckingResult *m = s.length ? [size firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] : nil;
        if (m) t.stringValue = [NSString stringWithFormat:@"%@ on disk (%@ bytes)", [s substringWithRange:[m rangeAtIndex:2]], [s substringWithRange:[m rangeAtIndex:1]]];
        else if ([s containsString:@"\u25B8"] && iw_url(w)) t.stringValue = iw_url(w).URLByDeletingLastPathComponent.path;
    });
}

// the Label row after Modified (General's second date row)
static void iw_label_row(NSView *general) {
    NSStackView *rows = nil;
    for (NSView *v in general.subviews) if ([v isKindOfClass:NSStackView.class]) rows = (NSStackView *)v;
    if (!rows) return;
    NSView *after = nil, *dateLabel = nil, *dateValue = nil;
    int dates = 0;
    for (NSView *row in rows.arrangedSubviews) {
        for (NSView *s in row.subviews) if ([s isKindOfClass:TPSLabelPicker.class]) { [(TPSLabelPicker *)s refresh]; return; }
        NSView *d = nil, *l = nil;
        for (NSView *s in row.subviews) if (iw_is(s, "TDateTextField")) d = s; else if ([s isKindOfClass:NSTextField.class]) l = s;
        if (d && ++dates == 2) { after = row; dateValue = d; dateLabel = l; }
    }
    if (!after || !dateLabel) return;
    NSView *row = [[NSView alloc] initWithFrame:NSZeroRect];
    NSTextField *label = [NSTextField labelWithString:@"Label:"];
    label.font = iw_lucida(11, NO);
    label.alignment = NSTextAlignmentRight;
    TPSLabelPicker *picker = [[TPSLabelPicker alloc] initWithFrame:NSZeroRect];
    for (NSView *v in @[label, picker]) { v.translatesAutoresizingMaskIntoConstraints = NO; [row addSubview:v]; }
    [rows insertArrangedSubview:row atIndex:[rows.arrangedSubviews indexOfObject:after] + 1];
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:18],
        [row.widthAnchor constraintEqualToAnchor:after.widthAnchor],
        [label.trailingAnchor constraintEqualToAnchor:dateLabel.trailingAnchor],
        [label.topAnchor constraintEqualToAnchor:row.topAnchor],
        [picker.leadingAnchor constraintEqualToAnchor:dateValue.leadingAnchor constant:-1],
        [picker.topAnchor constraintEqualToAnchor:row.topAnchor]]];
    [picker refresh];
}

static char kShiftedKey;
static void iw_general_rows(NSView *general) {
    NSStackView *rows = nil;
    for (NSView *v in general.subviews) if ([v isKindOfClass:NSStackView.class]) rows = (NSStackView *)v;
    if (!rows) return;
    if (!objc_getAssociatedObject(rows, &kShiftedKey)) {
        for (NSLayoutConstraint *c in general.constraints) {
            BOOL first = c.firstItem == rows && c.firstAttribute == NSLayoutAttributeLeading, second = c.secondItem == rows && c.secondAttribute == NSLayoutAttributeLeading;
            if (!first && !second) continue;
            c.constant += first ? -4 : 4;
            objc_setAssociatedObject(rows, &kShiftedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            break;
        }
    }
    for (NSView *r in rows.arrangedSubviews) {
        CGFloat gap = rows.spacing;
        if (iw_is(r, "TTitleAndValueView")) gap = 1;
        else if ([r.subviews.firstObject isKindOfClass:TPSLabelPicker.class] || [r.subviews.lastObject isKindOfClass:TPSLabelPicker.class]) gap = 4;      // SL: 16 from the box to the next art; 4 keeps sections on whole points
        else for (NSView *s in r.subviews) if ([s isKindOfClass:NSButton.class] && iw_checkbox(((NSButton *)s).cell)) gap = -1;
        if ([rows customSpacingAfterView:r] != gap) [rows setCustomSpacing:gap afterView:r];
    }
}

@interface TPSInfoBackdrop : NSView @end

void tps_dump_window(NSWindow *w) {
    NSMutableString *m = [NSMutableString stringWithFormat:@"info: dump %@ style %lu min %@ max %@ url %@\n", w.title, (unsigned long)w.styleMask,
                          NSStringFromSize(w.minSize), NSStringFromSize(w.maxSize), iw_url(w)];
    __block void (^rec)(NSView *, int) = nil;
    void (^r)(NSView *, int) = ^(NSView *v, int depth) {
        NSRect f = [v convertRect:v.bounds toView:nil];
        [m appendFormat:@"%*s%@ %@%@ vc=%@", depth * 2, "", v.class, NSStringFromRect(f), v.hidden ? @" HIDDEN" : @"",
         [v.nextResponder isKindOfClass:NSViewController.class] ? NSStringFromClass(v.nextResponder.class) : @"-"];
        if ([v isKindOfClass:NSTextField.class]) [m appendFormat:@" \"%@\" %@ %.0f", ((NSTextField *)v).stringValue, ((NSTextField *)v).font.fontName, ((NSTextField *)v).font.pointSize];
        if ([v isKindOfClass:NSButton.class]) [m appendFormat:@" btn \"%@\" bezel %lu", ((NSButton *)v).title, (unsigned long)((NSButton *)v).bezelStyle];
        [m appendString:@"\n"];
        for (NSView *s in v.subviews) rec(s, depth + 1);
    };
    rec = r;
    rec(w.contentView.superview ?: w.contentView, 0);      // from the frame view: titlebar + toolbar too
    iw_log(m);
}

static char kGrowCornerKey;
static void iw_scrollers(NSStackView *stack) {
    NSScrollView *outer = stack.enclosingScrollView;
    if (outer && !objc_getAssociatedObject(outer, &kGrowCornerKey)) {
        objc_setAssociatedObject(outer, &kGrowCornerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [TPSCarousel adoptLegacyScrollers:outer];
        [outer tile];
    }
    iw_walk(stack, ^(NSView *v) { if ([v isKindOfClass:NSScrollView.class]) [TPSCarousel adoptLegacyScrollers:(NSScrollView *)v]; });
}

// SL selects the first section's header when the window opens (after AppKit's own initial first responder)
static void iw_focus_first(NSWindow *w, NSStackView *stack) {
    if (objc_getAssociatedObject(w, &kFocusedKey) || !w.isKeyWindow) return;
    NSButton *first = iw_header_button(iw_section(stack, "TInfoWindowCommentsViewController"));
    if (!first) return;
    objc_setAssociatedObject(w, &kFocusedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSEvent *e = NSApp.currentEvent;                      // a file's window opens with focus in the comments text: take it, unless a click put it there
    BOOL clicked = e.window == w && (e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeLeftMouseUp);
    if (!clicked || ![w.firstResponder isKindOfClass:NSText.class]) [w makeFirstResponder:first];
}

static void iw_style(NSStackView *stack) {
    NSWindow *w = stack.window;
    if (!iw_window(w)) return;
    if (!objc_getAssociatedObject(w, &kStyledKey)) {
        objc_setAssociatedObject(w, &kStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        w.backgroundColor = iw_gray(237);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ tps_dump_window(w); });
    }
    NSView *header = iw_section(stack, "TInfoWindowSimpleHeaderViewController");
    NSView *comments = iw_section(stack, "TInfoWindowCommentsViewController");
    iw_walk(stack, ^(NSView *v) {
        if ([v isKindOfClass:NSControl.class] || [v isKindOfClass:NSTextView.class]) {
            NSFont *f = [(id)v font];
            if (f && [f.fontName hasPrefix:@"."]) {
                NSFont *l = iw_lucida(f.pointSize, (f.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0);
                if (l) [(id)v setFont:l];
            }
        }
        if ([v isKindOfClass:NSBox.class] && ((NSBox *)v).boxType == NSBoxSeparator && v.alphaValue > 0) v.alphaValue = 0;   // drawn by the backdrop
        if ([v isKindOfClass:NSButton.class] && [((NSButton *)v).cell isKindOfClass:NSButtonCell.class] && iw_cell_drawn(((NSButton *)v).cell, v)) {
            NSButton *b = (NSButton *)v;
            if (iw_disclosure(b.cell)) b.focusRingType = NSFocusRingTypeNone;
            if (b.subviews.count && [b.cell respondsToSelector:@selector(_updateSubviewsInView:includeTitleTextField:)]) {   // AppKit's subview rendering, set up
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(b.cell, @selector(_updateSubviewsInView:includeTitleTextField:), b, YES);   // before the button was ours
                b.needsDisplay = YES;
            }
        }
        if ([v isKindOfClass:NSScrollView.class] && [v isDescendantOf:comments] && ((NSScrollView *)v).borderType != NSNoBorder) ((NSScrollView *)v).borderType = NSNoBorder;
    });
    if (header) iw_walk(header, ^(NSView *v) {     // header: "Modified: …" in SL's grey
        if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).font.pointSize < 12) ((NSTextField *)v).textColor = iw_gray(70);
    });
    NSTextField *cl = iw_header_label(iw_header_button(comments));
    if (cl && ![cl.stringValue isEqualToString:@"Spotlight Comments:"]) cl.stringValue = @"Spotlight Comments:";
    if (cl && ![cl.font.fontName isEqualToString:@"LucidaGrande"]) cl.font = iw_lucida(11, NO);     // SL's headers are all regular
    id cvc = comments.nextResponder;                         // expanded as Finder remembers it (moving the section had collapsed it)
    SEL pe = NSSelectorFromString(@"prefExpanded"), ex = NSSelectorFromString(@"expanded"), se = NSSelectorFromString(@"setExpanded:");
    if ([cvc respondsToSelector:pe] && [cvc respondsToSelector:se] && ((BOOL (*)(id, SEL))objc_msgSend)(cvc, pe) && !((BOOL (*)(id, SEL))objc_msgSend)(cvc, ex))
        ((void (*)(id, SEL, BOOL))objc_msgSend)(cvc, se, YES);
    NSView *general = iw_section(stack, "TInfoWindowGeneralViewController");
    if (general) { iw_label_row(general); iw_general_rows(general); }
    iw_values(stack, header, w);
    iw_scrollers(stack);
    NSView *doc = stack.superview;
    TPSInfoBackdrop *bd = nil;
    for (NSView *v in doc.subviews) if ([v isKindOfClass:TPSInfoBackdrop.class]) bd = (TPSInfoBackdrop *)v;
    if (!bd) {
        bd = [[TPSInfoBackdrop alloc] initWithFrame:doc.bounds];
        bd.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [doc addSubview:bd positioned:NSWindowBelow relativeTo:nil];
        stack.enclosingScrollView.drawsBackground = NO;
    }
    if (!NSEqualRects(bd.frame, doc.bounds)) bd.frame = doc.bounds;
    bd.needsDisplay = YES;
    if (w.isKeyWindow) dispatch_async(dispatch_get_main_queue(), ^{ iw_focus_first(w, stack); });
}

// selected header label: SL's white bold with a dark drop shadow
static void iw_header_labels(NSStackView *stack) {
    for (NSView *s in stack.arrangedSubviews) {
        NSButton *b = iw_header_button(s);
        NSTextField *l = b ? iw_header_label(b) : nil;
        if (!l) continue;
        BOOL sel = iw_selected_header(b);
        NSShadow *sh = nil;
        if (sel) { sh = [NSShadow new]; sh.shadowOffset = NSMakeSize(0, -1); sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.5]; sh.shadowBlurRadius = 0; }
        l.font = iw_lucida(11, sel);
        l.textColor = sel ? NSColor.whiteColor : NSColor.blackColor;
        l.shadow = sh;
        [b setNeedsDisplay:YES];
    }
}

@implementation TPSInfoBackdrop {
    __weak NSWindow *_observed;
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSStackView *)stack { for (NSView *v in self.superview.subviews) if ([v isKindOfClass:NSStackView.class]) return (NSStackView *)v; return nil; }
- (void)viewWillMoveToWindow:(NSWindow *)w {
    if (_observed) {
        [_observed removeObserver:self forKeyPath:@"firstResponder"];
        for (NSString *n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:_observed];
    }
    _observed = w;
    if (!w) return;
    [w addObserver:self forKeyPath:@"firstResponder" options:0 context:NULL];
    for (NSString *n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:n object:w];
}
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)x { [self changed]; }
- (void)changed {
    NSStackView *s = self.stack;
    if (!s) return;
    NSWindow *w = self.window;
    static NSMapTable *last;                                  // SL always has a section selected: focus that falls to nothing goes back
    if (!last) last = [NSMapTable weakToWeakObjectsMapTable];
    NSResponder *fr = w.firstResponder;
    BOOL header = NO;
    for (NSView *sec in s.arrangedSubviews) if (fr && iw_header_button(sec) == (id)fr) header = YES;
    if (header) [last setObject:fr forKey:w];
    else if (fr == w && w.isKeyWindow) {
        NSButton *b = [last objectForKey:w];
        if (b.window == w && !b.hiddenOrHasHiddenAncestor) dispatch_async(dispatch_get_main_queue(), ^{ if (w.firstResponder == w) [w makeFirstResponder:b]; });
    }
    iw_header_labels(s);
    self.needsDisplay = YES;
    if (w.isKeyWindow) dispatch_async(dispatch_get_main_queue(), ^{ iw_focus_first(w, s); });
}
- (void)drawRect:(NSRect)r {
    [iw_gray(237) setFill];
    NSRectFill(r);
    NSStackView *stack = self.stack;
    if (!stack) return;
    NSView *header = iw_section(stack, "TInfoWindowSimpleHeaderViewController");
    NSView *comments = iw_section(stack, "TInfoWindowCommentsViewController");
    CGFloat W = NSWidth(self.bounds);
    [iw_gray(137) setFill];
    iw_walk(stack, ^(NSView *v) {
        if (![v isKindOfClass:NSBox.class] || ((NSBox *)v).boxType != NSBoxSeparator || v.hiddenOrHasHiddenAncestor || [v isDescendantOf:header]) return;
        NSRect f = [v convertRect:v.bounds toView:self];
        NSRectFill(NSMakeRect(0, floor(NSMidY(f)), W, 1));
    });
    for (NSView *s in stack.arrangedSubviews) {        // the selected section header's bar (grey when the window isn't key)
        NSButton *b = iw_header_button(s);
        if (!b || s.hiddenOrHasHiddenAncestor || !iw_selected_header(b)) continue;
        NSRect f = [b convertRect:b.bounds toView:self];
        CGFloat top = NSMinY(f) + floor((NSHeight(f) - 13) / 2) - 2;
        NSImage *bar = [TPSCarousel pixelArt:iw_active(self.window) ? @"infobar-active" : @"infobar-inactive"];
        NSDictionary *h = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
        [bar drawInRect:NSMakeRect(4, top, 1, 17) fromRect:NSMakeRect(0, 0, 1, 17) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:h];
        [bar drawInRect:NSMakeRect(5, top, W - 10, 17) fromRect:NSMakeRect(1, 0, 1, 17) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:h];
        [bar drawInRect:NSMakeRect(W - 5, top, 1, 17) fromRect:NSMakeRect(2, 0, 1, 17) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:h];
    }
    iw_walk(comments, ^(NSView *v) {                    // the comments box: white, SL's 1-px border (darker on top)
        if (![v isKindOfClass:NSScrollView.class] || v.hiddenOrHasHiddenAncestor) return;
        NSRect f = NSInsetRect([v convertRect:v.bounds toView:self], -1, -1);
        [iw_gray(190) setFill]; NSFrameRect(f);
        [iw_gray(142) setFill]; NSRectFill(NSMakeRect(NSMinX(f), NSMinY(f), NSWidth(f), 1));
    });
}
@end

@interface TPS_TDateTextField : NSTextField @end
@implementation TPS_TDateTextField
- (void)reformat { ZKOrig(void); iw_date_apply(self); }
- (void)formatToFit { ZKOrig(void); iw_date_apply(self); }
- (NSSize)intrinsicContentSize {
    NSSize s = ZKOrig(NSSize);
    if (!iw_window(self.window) || !self.cell.wraps || NSWidth(self.frame) < 20) return s;
    NSSize c = [self.cell cellSizeForBounds:NSMakeRect(0, 0, NSWidth(self.frame), CGFLOAT_MAX)];
    return NSMakeSize(s.width, MAX(s.height, ceil(c.height)));
}
- (void)setFrameSize:(NSSize)n {
    BOOL w = n.width != NSWidth(self.frame);
    ZKOrig(void, n);
    if (w && self.cell.wraps && iw_window(self.window)) [self invalidateIntrinsicContentSize];
}
@end

// key/value rows: labels end at SL's column (General: ink 62, values from 68; More Info: its widest label from 15, values 6 on)
@interface TPS_TTitleAndValueView : NSView @end
@implementation TPS_TTitleAndValueView
- (void)layout {
    ZKOrig(void);
    if (!iw_window(self.window)) return;
    NSView *stack = self.superview;
    while (stack && !iw_is(stack, "TInfoWindowStackView")) stack = stack.superview;
    NSTextField *t = [self respondsToSelector:@selector(titleField)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(titleField)) : nil;
    NSView *v = [self respondsToSelector:@selector(valueView)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(valueView)) : nil;
    if (!stack || !t || !v || t.hidden) return;
    CGFloat col = 66;                                         // General: SL's fixed column
    NSView *meta = self.superview;
    while (meta && !iw_is(meta, "TInfoWindowSpotlightMetaDataStackView")) meta = meta.superview;
    if (meta) {                                               // More Info: right-aligned to its widest label (ink from 15, the value 6 after)
        __block CGFloat widest = 0;
        iw_walk(meta, ^(NSView *r) {
            if (!iw_is(r, "TTitleAndValueView") || ![r respondsToSelector:@selector(titleField)]) return;
            NSTextField *lt = ((id (*)(id, SEL))objc_msgSend)(r, @selector(titleField));
            if (!lt.hidden) widest = MAX(widest, round([lt.attributedStringValue boundingRectWithSize:NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX)
                                             options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesDeviceMetrics].size.width));   // its ink
        });
        col = 15 + widest + 4;                                // ink from 15; a label's ink ends 4 before the column (as General's 62/66)
    }
    CGFloat right = [self convertPoint:NSMakePoint(col, 0) fromView:stack].x, left = [self convertPoint:NSMakePoint(col - 0.5, 0) fromView:stack].x;
    if (t.alignment != NSTextAlignmentRight) t.alignment = NSTextAlignmentRight;
    if (NSMaxX(t.frame) != right) [t setFrameOrigin:NSMakePoint(right - NSWidth(t.frame), NSMinY(t.frame))];     // moved only: a resize here
    if (NSMinX(v.frame) != left) [v setFrameOrigin:NSMakePoint(left, NSMinY(v.frame))];                         // fights the layout engine
}
@end

@interface TPS_NSScrollView_info : NSScrollView @end
@implementation TPS_NSScrollView_info
- (void)tile {
    ZKOrig(void);
    if (!objc_getAssociatedObject(self, &kGrowCornerKey)) return;
    growbox_refresh(self.window);
    if (!self.hasVerticalScroller || self.verticalScroller.hidden) return;
    NSRect f = self.verticalScroller.frame;
    if (NSHeight(f) <= 15) return;
    if (!self.isFlipped) f.origin.y += 15;
    f.size.height -= 15;
    self.verticalScroller.frame = f;
}
@end

@interface TPS_TInfoWindowCommentsViewController : NSViewController @end
@implementation TPS_TInfoWindowCommentsViewController
- (BOOL)expandedDefaultValue { return YES; }      // SL shows Spotlight Comments open
@end

@interface TPS_TInfoWindowStackView : NSStackView @end
@implementation TPS_TInfoWindowStackView
- (void)layout { ZKOrig(void); iw_style(self); }
- (void)didAddSubview:(NSView *)v {
    ZKOrig(void, v);
    __weak NSStackView *s = self;
    dispatch_async(dispatch_get_main_queue(), ^{      // SL's order: Spotlight Comments right under the header
        NSStackView *st = s;
        NSView *c = st ? iw_section(st, "TInfoWindowCommentsViewController") : nil, *g = st ? iw_section(st, "TInfoWindowGeneralViewController") : nil;
        if (!c || !g) return;
        NSUInteger ci = [st.arrangedSubviews indexOfObject:c], gi = [st.arrangedSubviews indexOfObject:g];
        if (ci <= gi) return;
        [st removeArrangedSubview:c];
        [st insertArrangedSubview:c atIndex:gi];
        id vc = c.nextResponder;                                   // the move mustn't cost it Finder's remembered state
        SEL pe = NSSelectorFromString(@"prefExpanded"), ex = NSSelectorFromString(@"expanded"), se = NSSelectorFromString(@"setExpanded:");
        if ([vc respondsToSelector:pe] && [vc respondsToSelector:se] && ((BOOL (*)(id, SEL))objc_msgSend)(vc, pe) && !((BOOL (*)(id, SEL))objc_msgSend)(vc, ex))
            ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, se, YES);
    });
}
@end

// ---- the sharing table and its padlock: SL's images (Finder's User/Group/Everyone icons, SecurityInterface's lock @2x) ----

static NSImage *iw_sl_image(NSString *art, CGFloat pt) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@@%g", art, pt];
    if (!cache[key]) {
        NSImage *src = pt ? [TPSCarousel art:art] : [TPSCarousel pixelArt:art];
        if (!src) return nil;
        NSImage *img = src;
        if (pt) {                                             // the lock's 33-px art is SL's small padlock at 2x: its own pixels, 16.5 pt
            CGImageRef cg = [src CGImageForProposedRect:NULL context:nil hints:nil];
            NSBitmapImageRep *rep = cg ? [[NSBitmapImageRep alloc] initWithCGImage:cg] : nil;
            if (!rep) return nil;
            rep.size = NSMakeSize(pt, pt);
            img = [[NSImage alloc] initWithSize:rep.size]; [img addRepresentation:rep];
        }
        cache[key] = img;
    }
    return cache[key];
}
static NSImage *iw_sl_named(NSString *n) {
    if ([n isEqualToString:NSImageNameLockLockedTemplate]) return iw_sl_image(@"lock-locked-1x", 0);
    if ([n isEqualToString:NSImageNameLockUnlockedTemplate]) return iw_sl_image(@"lock-unlocked", 16.5);
    if ([n isEqualToString:NSImageNameUser]) return iw_sl_image(@"privs-user", 0);
    if ([n isEqualToString:NSImageNameUserGroup]) return iw_sl_image(@"privs-group", 0);
    if ([n isEqualToString:NSImageNameEveryone]) return iw_sl_image(@"privs-everyone", 0);
    return nil;
}
@interface TPS_NSImage_named : NSImage @end
@implementation TPS_NSImage_named
+ (NSImage *)imageNamed:(NSImageName)n { return iw_sl_named(n) ?: ZKOrig(NSImage *, n); }
@end

// a sharing row's icon: one person = a user, two = a group, three = everyone (the symbol's name, the image's name, or its shape)
static NSString *iw_privs_art(NSImage *img) {
    if (!img) return nil;
    NSString *sym = nil;
    @try { sym = [[img.representations.firstObject valueForKey:@"_vectorGlyph"] valueForKey:@"_name"]; } @catch (__unused NSException *e) {}
    NSString *n = sym ?: img.name;
    if (n.length) {
        if ([n containsString:@"person.3"] || [n containsString:@"Everyone"]) return @"privs-everyone";
        if ([n containsString:@"person.2"] || [n containsString:@"Group"]) return @"privs-group";
        if ([n containsString:@"person"] || [n containsString:@"User"]) return @"privs-user";
    }
    CGFloat r = img.size.height > 0 ? img.size.width / img.size.height : 1;
    return r < 1.25 ? @"privs-user" : r < 1.7 ? @"privs-group" : @"privs-everyone";
}
static BOOL iw_is_sl_privs(NSImage *img) {
    for (NSString *a in @[@"privs-user", @"privs-group", @"privs-everyone"]) if (img == iw_sl_image(a, 0)) return YES;
    return NO;
}
// Finder binds the row's icon (no setImage:), so the row puts SL's in whenever it's filled, laid out or drawn
static void iw_privs_row(NSTableCellView *cell) {
    for (NSView *v in cell.subviews) {
        if (![v isKindOfClass:NSImageView.class]) continue;
        NSImageView *iv = (NSImageView *)v;
        if (iv.image && !iw_is_sl_privs(iv.image)) {
            NSImage *sl = iw_sl_image(iw_privs_art(iv.image), 0);
            if (sl) { iv.image = sl; iv.contentTintColor = nil; }
        }
        if (iv.imageScaling != NSImageScaleNone) iv.imageScaling = NSImageScaleNone;      // SL's 16-pt art as drawn
        NSRect r = NSMakeRect(3, cell.isFlipped ? -1 : NSHeight(cell.bounds) + 1 - 16, 16, 16);   // SL: 9 into the table, the full 16-pt row
        if (!NSEqualRects(iv.frame, r)) iv.frame = r;
    }
    for (NSView *v in cell.subviews) {                        // the name: SL's 32 into the table (field 24 in the cell), caps 4 under the row top
        if (![v isKindOfClass:NSTextField.class] || v.hidden) continue;
        NSTextField *t = (NSTextField *)v; NSFont *f = t.font;
        CGFloat h = ceil(f.ascender - f.descender) + 1, y = 3 + f.capHeight - f.ascender - 1.5;
        NSRect r = NSMakeRect(24, cell.isFlipped ? y : NSHeight(cell.bounds) - y - h, MAX(0, NSWidth(cell.bounds) - 24), h);
        if (!NSEqualRects(t.frame, r)) t.frame = r;
    }
}
@interface TPS_TPrivsTableNameCellView : NSTableCellView @end
@implementation TPS_TPrivsTableNameCellView
- (void)setObjectValue:(id)o { ZKOrig(void, o); iw_privs_row(self); }
- (void)layout { ZKOrig(void); iw_privs_row(self); }
- (void)viewWillDraw { ZKOrig(void); iw_privs_row(self); }
@end

void infowindow_install(void) {
    BOOL cell = ZKSwizzle(TPS_NSButtonCell_info, NSButtonCell) && ZKSwizzle(TPS_NSButton_info, NSButton);
    BOOL button = objc_getClass("TButton") && ZKSwizzle(TPS_TButton_info, TButton);
    BOOL stack = objc_getClass("TInfoWindowStackView") && ZKSwizzle(TPS_TInfoWindowStackView, TInfoWindowStackView);
    BOOL comments = objc_getClass("TInfoWindowCommentsViewController") && ZKSwizzle(TPS_TInfoWindowCommentsViewController, TInfoWindowCommentsViewController);
    BOOL dates = objc_getClass("TDateTextField") && ZKSwizzle(TPS_TDateTextField, TDateTextField);
    BOOL rows = objc_getClass("TTitleAndValueView") && ZKSwizzle(TPS_TTitleAndValueView, TTitleAndValueView);
    BOOL scroll = ZKSwizzle(TPS_NSScrollView_info, NSScrollView);
    BOOL controls = ZKSwizzle(TPS_NSPopUpButtonCell_info, NSPopUpButtonCell) && ZKSwizzle(TPS_NSTextFieldCell_info, NSTextFieldCell) && ZKSwizzle(TPS_NSTableHeaderView_info, NSTableHeaderView)
        && ZKSwizzle(TPS_NSTableView_info, NSTableView) && ZKSwizzle(TPS_NSTableHeaderCell_info, NSTableHeaderCell) && (!objc_getClass("TEditTextField") || ZKSwizzle(TPS_TEditTextField_info, TEditTextField))
        && (!objc_getClass("NSSegmentItemBezelView") || ZKSwizzle(TPS_NSSegmentItemBezelView_info, NSSegmentItemBezelView))
        && (!objc_getClass("TSegmentedControl") || ZKSwizzle(TPS_TSegmentedControl_info, TSegmentedControl));
    BOOL images = ZKSwizzle(TPS_NSImage_named, NSImage) && objc_getClass("TPrivsTableNameCellView") && ZKSwizzle(TPS_TPrivsTableNameCellView, TPrivsTableNameCellView);
    // SL has no tags field: the plain header (icon, name, size, modified) instead of the tagging one
    Class tag = objc_getClass("TInfoWindowTaggingHeaderViewController"), simple = objc_getClass("TInfoWindowSimpleHeaderViewController");
    Method m = tag ? class_getClassMethod(tag, @selector(controller)) : NULL;
    BOOL header = m && simple && class_getClassMethod(simple, @selector(controller)) != m;
    if (header) method_setImplementation(m, imp_implementationWithBlock(^id(id cls) { return ((id (*)(id, SEL))objc_msgSend)(simple, @selector(controller)); }));
    iw_log([NSString stringWithFormat:@"install: infowindow NSButtonCell %@ TButton %@ TInfoWindowStackView %@ comments %@ header %@ dates %@ rows %@ scroll %@ sl-images %@ sl-controls %@",
            cell ? @"OK" : @"FAILED", button ? @"OK" : @"FAILED", stack ? @"OK" : @"FAILED", comments ? @"OK" : @"FAILED", header ? @"OK" : @"FAILED",
            dates ? @"OK" : @"FAILED", rows ? @"OK" : @"FAILED", scroll ? @"OK" : @"FAILED", images ? @"OK" : @"FAILED", controls ? @"OK" : @"FAILED"]);
}
