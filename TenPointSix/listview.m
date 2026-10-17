#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "tpsfinder.h"
#import "titlebar.h"
#import <stdio.h>
#import <time.h>

static const CGFloat kRow = 19, kBand = 18, kHeader = 16, kFinderRow = 20;
static const CGFloat kRowCaps = 5.5, kHeaderCaps = 4, kLabelTop = 1.5;
static const CGFloat kNameX = 20, kTextX = 12, kSizeRight = 12;
static const CGFloat kHeaderNameX = 46, kHeaderX = 12, kHeaderSizeRight = 15;

static void lv_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL lv_is(id o, const char *c) { Class k = objc_getClass(c); return k && [o isKindOfClass:k]; }
static NSColor *lv_rgb(unsigned c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }
static NSFont *lv_font(CGFloat size) { return [NSFont fontWithName:@"LucidaGrande" size:size] ?: [NSFont systemFontOfSize:size]; }
static id lv_kv(id o, NSString *k) { @try { return [o valueForKey:k]; } @catch (__unused NSException *e) { return nil; } }
static BOOL lv_bool(id o, NSString *k) { return [lv_kv(o, k) boolValue]; }
static BOOL lv_active(NSWindow *w) { return NSApp.isActive && (w.isKeyWindow || w.isMainWindow); }

static void lv_place(NSTextField *t, NSView *host, CGFloat caps, CGFloat x, CGFloat right) {
    if (!t) return;
    NSFont *f = t.font;
    CGFloat h = ceil(f.ascender - f.descender) + 1, y = caps + f.capHeight - f.ascender - kLabelTop;
    NSRect r = NSMakeRect(x, host.isFlipped ? y : NSHeight(host.bounds) - y - h, MAX(0, NSWidth(host.bounds) - x - right), h);
    if (!NSEqualRects(t.frame, r)) t.frame = r;
}

@interface TPS_NSColor_list : NSColor @end
@implementation TPS_NSColor_list
+ (NSArray<NSColor *> *)alternatingContentBackgroundColors { return @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }
+ (NSArray<NSColor *> *)controlAlternatingRowBackgroundColors { return @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }
@end

static NSFont *lv_sl_font(NSFont *f) { return !f || [f.fontName isEqualToString:@"LucidaGrande"] ? f : lv_font(f.pointSize == 13 ? 12 : f.pointSize); }

static void lv_fonts(id vc) {
    for (NSString *n in @[@"_nameCellViewFont", @"_cellViewFont", @"_monospacedDigitsCellViewFont"]) {
        Ivar iv = class_getInstanceVariable(object_getClass(vc), n.UTF8String);
        id f = iv ? object_getIvar(vc, iv) : nil;
        if ([f isKindOfClass:NSFont.class] && lv_sl_font(f) != f) object_setIvarWithStrongDefault(vc, iv, lv_sl_font(f));
    }
}

@interface TPS_TListViewController : NSViewController @end
@implementation TPS_TListViewController
- (double)rowHeightForIconAndText { lv_fonts(self); double h = ZKOrig(double); return h == kFinderRow ? kRow : h; }
- (double)outlineView:(NSOutlineView *)ov heightOfRowByItem:(id)item {
    lv_fonts(self);
    double h = ZKOrig(double, ov, item);
    if ([self respondsToSelector:@selector(outlineView:isGroupItem:)] && [(id<NSOutlineViewDelegate>)self outlineView:ov isGroupItem:item]) return kHeader;
    return h == kFinderRow ? kRow : h;
}
@end

static NSView *lv_list(NSView *v) {
    for (; v; v = v.superview) if ([v isKindOfClass:NSScrollView.class]) return lv_is(((NSScrollView *)v).documentView, "TListView") ? ((NSScrollView *)v).documentView : nil;
    return nil;
}

@interface TPS_TListView : NSOutlineView @end
@implementation TPS_TListView
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
    if (self.style != NSTableViewStylePlain) self.style = NSTableViewStylePlain;
    if (self.enclosingScrollView) [TPSCarousel adoptLegacyScrollers:self.enclosingScrollView];
}
- (NSRect)frameOfOutlineCellAtRow:(NSInteger)row {
    static BOOL busy;
    NSRect f = ZKOrig(NSRect, row);
    NSUInteger oc = [self.tableColumns indexOfObject:self.outlineTableColumn];
    if (busy || NSWidth(f) <= 0 || oc == NSNotFound) return f;
    busy = YES;
    NSRect cell = [self frameOfCellAtColumn:oc row:row];
    busy = NO;
    return NSMakeRect(NSMinX(cell) - 20, NSMinY([self rectOfRow:row]), 13, 17);
}
- (NSView *)makeViewWithIdentifier:(NSUserInterfaceItemIdentifier)ident owner:(id)owner {
    if (![ident isEqualToString:NSOutlineViewDisclosureButtonKey]) return ZKOrig(NSView *, ident, owner);
    TPSDisclosureButton *b = [[TPSDisclosureButton alloc] initWithFrame:NSMakeRect(0, 0, 13, 17)];
    b.identifier = ident; b.bordered = NO; b.title = @""; b.imagePosition = NSNoImage;
    [b setButtonType:NSButtonTypeOnOff];
    b.target = self; b.action = NSSelectorFromString(@"_outlineControlClicked:");
    return b;
}
- (void)_outlineControlClicked:(id)sender {
    ZKOrig(void, sender);
    if (![sender isKindOfClass:TPSDisclosureButton.class]) return;
    NSInteger row = [self rowForView:sender];
    if (row >= 0) [(TPSDisclosureButton *)sender animateToggleTo:[self isItemExpanded:[self itemAtRow:row]]];
}
@end

@interface TPS_TListRowView : NSTableRowView @end
@implementation TPS_TListRowView
- (void)drawSelectionInRect:(NSRect)r {
    [(self.isEmphasized ? lv_rgb(0x3875d7) : lv_rgb(0xd4d4d4)) setFill];
    CGFloat h = MIN(kBand, NSHeight(self.bounds));
    NSRectFill(NSMakeRect(0, self.isFlipped ? 0 : NSHeight(self.bounds) - h, NSWidth(self.bounds), h));
}
@end

@interface TPSListHeaderBack : NSView @end
@implementation TPSListHeaderBack
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    NSArray *names = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    for (NSString *n in names) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window) for (NSString *n in names) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:n object:self.window];
}
- (void)refresh { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty {
    BOOL active = lv_active(self.window);
    CGFloat end = 0;
    for (NSView *c in self.superview.subviews) {
        if (!lv_is(c, "TListHeaderCellView") || c.hidden || NSWidth(c.frame) <= 0) continue;
        NSRect f = [self convertRect:c.bounds fromView:c];
        BOOL sorted = !lv_bool(c, @"sortTriangleHidden"), pressed = lv_bool(c, @"pressed");
        NSString *press = pressed ? @"-pressed" : @"";
        NSString *arrow = sorted ? [NSString stringWithFormat:@"arrow-blue%@-select%@", press, lv_bool(c, @"sortAscending") ? @"up" : @"down"] : nil;
        [TPSCarousel drawHeaderCell:NSMakeRect(NSMinX(f), -1, NSWidth(f), 17) piece:[(sorted && active ? @"blue" : @"clear") stringByAppendingString:press] arrow:arrow];
        end = MAX(end, NSMaxX(f));
    }
    if (end < NSWidth(self.bounds)) [TPSCarousel drawHeaderCell:NSMakeRect(end, -1, NSWidth(self.bounds) - end, 17) piece:@"clear" arrow:nil];
}
@end

static void lv_header_redraw(NSView *cell) {
    for (NSView *v in cell.superview.subviews) if ([v isKindOfClass:TPSListHeaderBack.class]) v.needsDisplay = YES;
}

static NSInteger lv_column(NSView *cell, NSOutlineView **outline) {
    NSOutlineView *ov = (NSOutlineView *)lv_list(cell);
    if (outline) *outline = ov;
    if (!ov) return -1;
    NSRect f = [ov convertRect:cell.bounds fromView:cell];
    return [ov columnAtPoint:NSMakePoint(NSMidX(f), NSMinY(ov.visibleRect) + 1)];
}
static BOOL lv_size_column(NSOutlineView *ov, NSInteger col) {
    if (!ov || col < 0) return NO;
    NSRange rows = [ov rowsInRect:ov.visibleRect];
    for (NSUInteger r = rows.location; r < NSMaxRange(rows); r++) {
        NSView *v = [ov viewAtColumn:col row:r makeIfNecessary:NO];
        if (v) return lv_is(v, "TListSizeCellView");
    }
    return NO;
}

static void lv_style_header_cell(NSView *cell) {
    NSOutlineView *ov = nil;
    NSInteger col = lv_column(cell, &ov);
    BOOL name = ov && col >= 0 && col == (NSInteger)[ov.tableColumns indexOfObject:ov.outlineTableColumn], size = lv_size_column(ov, col);
    for (NSView *v in cell.subviews) {
        if ([v isKindOfClass:NSTextField.class]) {
            NSTextField *t = (NSTextField *)v;
            if (![t.font.fontName isEqualToString:@"LucidaGrande"] || t.font.pointSize != 11) t.font = lv_font(11);
            if (![t.textColor isEqual:NSColor.blackColor]) t.textColor = NSColor.blackColor;
            NSTextAlignment a = size ? NSTextAlignmentRight : NSTextAlignmentLeft;
            if (t.alignment != a) t.alignment = a;
            lv_place(t, cell, kHeaderCaps, name ? kHeaderNameX : size ? 0 : kHeaderX, size ? kHeaderSizeRight : 0);
        } else if ((lv_is(v, "TUpdateLayerView") || v == lv_kv(cell, @"sortTriangleView")) && v.alphaValue > 0) v.alphaValue = 0;
    }
    lv_header_redraw(cell);
}

@interface TPS_TListHeaderCellView : NSTableCellView @end
@implementation TPS_TListHeaderCellView
- (void)layout { ZKOrig(void); lv_style_header_cell(self); }
- (void)updateLayer { ZKOrig(void); self.layer.backgroundColor = nil; }
- (void)setPressed:(BOOL)p { ZKOrig(void, p); lv_header_redraw(self); }
- (void)setSortAscending:(BOOL)a { ZKOrig(void, a); lv_header_redraw(self); }
- (void)setSortTriangleHidden:(BOOL)h { ZKOrig(void, h); lv_header_redraw(self); }
@end

@interface TPS_TListHeaderRowView : NSTableRowView @end
@implementation TPS_TListHeaderRowView
- (void)layout {
    ZKOrig(void);
    TPSListHeaderBack *bg = nil;
    for (NSView *v in self.subviews) {
        if ([v isKindOfClass:TPSListHeaderBack.class]) bg = (TPSListHeaderBack *)v;
        else if (lv_is(v, "NSBannerView") && v.alphaValue > 0) v.alphaValue = 0;
    }
    if (!bg) {
        bg = [[TPSListHeaderBack alloc] initWithFrame:self.bounds];
        [self addSubview:bg positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(bg.frame, self.bounds)) bg.frame = self.bounds;
    bg.needsDisplay = YES;
    for (NSView *v in self.subviews) if (lv_is(v, "TListHeaderCellView") && !v.hidden) lv_style_header_cell(v);
}
@end

@interface TPS_TListBaseCellView : NSTableCellView @end
@implementation TPS_TListBaseCellView
- (void)setTitleFont:(NSFont *)f { ZKOrig(void, lv_sl_font(f)); }
@end
@interface TPS_TListTextField : NSTextField @end
@implementation TPS_TListTextField
- (void)setFont:(NSFont *)f { ZKOrig(void, lv_sl_font(f)); }
@end

static NSTextField *lv_title(NSView *cell) { id t = lv_kv(cell, @"titleTextField"); return [t isKindOfClass:NSTextField.class] ? t : nil; }

@interface TPS_TListNameCellView : NSTableCellView @end
@implementation TPS_TListNameCellView
- (void)layout {
    ZKOrig(void);
    NSView *icon = lv_kv(self, @"iconImageView");
    if ([icon isKindOfClass:NSView.class] && NSWidth(icon.frame) == 16) {
        NSRect r = NSMakeRect(NSMinX(icon.frame), self.isFlipped ? 2 : NSHeight(self.bounds) - 2 - 16, 16, 16);
        if (!NSEqualRects(icon.frame, r)) icon.frame = r;
    }
    lv_place(lv_title(self), self, kRowCaps, kNameX, 2);
}
@end

@interface TPS_TListCellView : NSTableCellView @end
@implementation TPS_TListCellView
- (void)layout { ZKOrig(void); lv_place(lv_title(self), self, kRowCaps, kTextX, 2); }
@end

@interface TPS_TListSizeCellView : NSTableCellView @end
@implementation TPS_TListSizeCellView
- (void)layout {
    ZKOrig(void);
    NSTextField *t = lv_title(self);
    if (t.alignment != NSTextAlignmentRight) t.alignment = NSTextAlignmentRight;
    lv_place(t, self, kRowCaps, 0, kSizeRight);
}
@end

@interface TPSListCorner : NSView @end
@implementation TPSListCorner
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [TPSCarousel drawHeaderCell:NSMakeRect(0, -1, NSWidth(self.bounds), 17) piece:@"clear" arrow:nil]; }
@end

static void lv_icon_scrollers(NSScrollView *sv) {
    if ([tb_kind(sv.window) isEqualToString:@"unified"] && lv_is(sv.documentView, "TIconCollectionView")) [TPSCarousel adoptLegacyScrollers:sv];
}

@interface TPS_TScrollView_list : NSScrollView @end
@implementation TPS_TScrollView_list
- (void)viewDidMoveToWindow { ZKOrig(void); lv_icon_scrollers(self); }
- (void)tile {
    ZKOrig(void);
    lv_icon_scrollers(self);
    if (!lv_is(self.documentView, "TListView")) return;
    BOOL v = self.hasVerticalScroller && !self.verticalScroller.hidden && self.scrollerStyle == NSScrollerStyleLegacy;
    NSEdgeInsets si = self.scrollerInsets;
    if (si.top != (v ? kHeader : 0)) { si.top = v ? kHeader : 0; self.scrollerInsets = si; }
    TPSListCorner *corner = nil;
    for (NSView *s in self.subviews) if ([s isKindOfClass:TPSListCorner.class]) corner = (TPSListCorner *)s;
    if (!v) { [corner removeFromSuperview]; return; }
    if (!corner) { corner = [[TPSListCorner alloc] initWithFrame:NSZeroRect]; [self addSubview:corner]; }
    NSRect sf = self.verticalScroller.frame;
    NSRect cf = NSMakeRect(NSMinX(sf), self.isFlipped ? NSMinY(sf) - kHeader : NSMaxY(sf), NSWidth(sf), kHeader);
    if (!NSEqualRects(corner.frame, cf)) corner.frame = cf;
}
@end

void listview_install(void) {
    struct { const char *name; BOOL ok; } r[] = {
        {"NSColor", ZKSwizzle(TPS_NSColor_list, NSColor)},
        {"TListViewController", objc_getClass("TListViewController") && ZKSwizzle(TPS_TListViewController, TListViewController)},
        {"TListView", objc_getClass("TListView") && ZKSwizzle(TPS_TListView, TListView)},
        {"TListRowView", objc_getClass("TListRowView") && ZKSwizzle(TPS_TListRowView, TListRowView)},
        {"TListHeaderRowView", objc_getClass("TListHeaderRowView") && ZKSwizzle(TPS_TListHeaderRowView, TListHeaderRowView)},
        {"TListHeaderCellView", objc_getClass("TListHeaderCellView") && ZKSwizzle(TPS_TListHeaderCellView, TListHeaderCellView)},
        {"TListBaseCellView", objc_getClass("TListBaseCellView") && ZKSwizzle(TPS_TListBaseCellView, TListBaseCellView)},
        {"TListTextField", objc_getClass("TListTextField") && ZKSwizzle(TPS_TListTextField, TListTextField)},
        {"TListNameCellView", objc_getClass("TListNameCellView") && ZKSwizzle(TPS_TListNameCellView, TListNameCellView)},
        {"TListCellView", objc_getClass("TListCellView") && ZKSwizzle(TPS_TListCellView, TListCellView)},
        {"TListSizeCellView", objc_getClass("TListSizeCellView") && ZKSwizzle(TPS_TListSizeCellView, TListSizeCellView)},
        {"TScrollView", objc_getClass("TScrollView") && ZKSwizzle(TPS_TScrollView_list, TScrollView)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: list view"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    lv_log(m);
}
