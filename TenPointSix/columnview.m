#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "columnview.h"
#import "imagekit.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL column view (⌘3) — Finder's own TColumnView (NSBrowser) restyled in place, so navigation, keys,
// drag and drop, spring-loading, rename and Quick Look stay Finder's. Geometry and colours measured off the SL VM.

static void cv_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static const CGFloat kRow = 18, kBand = 17;   // SL: 18-pt pitch, 17-pt selection band
static const CGFloat kFinderWidth = 245, kWidth = 205;   // column widths: Finder's default → SL's (190 rows + 15 gutter)
static NSColor *cv_rgb(unsigned c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }

static NSFont *cv_font(void) {
    static NSFont *f;
    if (!f) f = [NSFont fontWithName:@"LucidaGrande" size:12] ?: [NSFont systemFontOfSize:12];
    return f;
}

// a row's frame in SL's layout: icon at x6, name from x27, branch arrow 4 pt from the right edge, 5 pt down
static void cv_style_row(NSTableRowView *row) {
    CGFloat w = row.bounds.size.width;
    BOOL flip = row.isFlipped;
    for (NSView *v in row.subviews) {
        if ([v isKindOfClass:NSTableCellView.class]) {
            v.frame = NSMakeRect(6, 0, MAX(0, w - 6 - 13), kRow);
        } else if ([v isKindOfClass:NSImageView.class]) {
            NSString *art = !row.selected ? @"column-arrow" : row.emphasized ? @"column-arrow-selected" : @"column-arrow-selected-gray";
            NSImageView *iv = (NSImageView *)v;
            iv.image = [TPSCarousel pixelArt:art];
            iv.imageScaling = NSImageScaleNone;
            iv.frame = NSMakeRect(w - 4 - 7, flip ? 5 : kRow - 5 - 7, 7, 7);
        } else if (v.class == NSView.class) {
            v.hidden = YES;                                // Sequoia's rounded selection pill
        }
    }
}

@interface TPS_TColumnView : NSBrowser @end
@implementation TPS_TColumnView
- (void)setRowHeight:(CGFloat)h {
    @try { ZKOrig(void, kRow); } @catch (__unused NSException *e) { ZKOrig(void, h); }   // matrix-delegate browsers refuse
}
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
    @try { if (self.rowHeight != kRow) [self setRowHeight:kRow]; } @catch (__unused NSException *e) {}
    for (NSView *v in self.subviews)                     // the browser's own scroll view: SL's horizontal scroller
        if ([v isKindOfClass:NSScrollView.class]) [TPSCarousel adoptLegacyScrollers:(NSScrollView *)v];
}
@end

// rows: Finder sizes them through the browser's per-row delegate (overriding NSBrowser.rowHeight) → SL's 18.
// Finder's default column width becomes SL's; a width the user dragged to stays
@interface TPS_TColumnViewController : NSObject @end
@implementation TPS_TColumnViewController
static double cv_finderRow;                              // Finder's normal row height (text/icon size dependent)
- (double)rowHeightForVariableIconAndText { cv_finderRow = ZKOrig(double); return kRow; }
- (double)browser:(NSBrowser *)b heightOfRow:(long long)row inColumn:(long long)col {
    double h = ZKOrig(double, b, row, col);
    return h == cv_finderRow || h == kRow ? kRow : h;    // group headers keep theirs
}
- (double)preferredColumnWidth { double w = ZKOrig(double); return w == kFinderWidth ? kWidth : w; }
- (double)browser:(NSBrowser *)b shouldSizeColumn:(long long)c forUserResize:(BOOL)user toWidth:(double)w {
    double r = ZKOrig(double, b, c, user, w);
    return !user && r == kFinderWidth ? kWidth : r;
}
@end

@interface TPS_TBrowserTableView : NSTableView @end
@implementation TPS_TBrowserTableView
- (void)setStyle:(NSTableViewStyle)s { ZKOrig(void, NSTableViewStylePlain); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
    if (self.style != NSTableViewStylePlain) self.style = NSTableViewStylePlain;
    if (self.enclosingScrollView) [TPSCarousel adoptBrowserColumnScroller:self.enclosingScrollView];
}
@end

// each column's scroll view: SL's resize corner (gradient + `||` grip) where AppKit draws its button, no divider line.
// Only Finder's columns (they carry our scroller).
static BOOL cv_ours(NSScrollView *s) {
    static Class sc;
    if (!sc) sc = NSClassFromString(@"_TtC11TenPointSix17TPSLegacyScroller");
    return sc && [s.verticalScroller isKindOfClass:sc];
}
// the preview column (SL's pane is its document) has no resize button in Sequoia: lay it out like the list columns —
// scroller between the content insets, SL's corner right under it
static BOOL cv_preview_column(NSScrollView *s) {
    static Class pc;
    if (!pc) pc = NSClassFromString(@"_TtC11TenPointSix16TPSColumnPreview");
    return pc && [s.documentView isKindOfClass:pc];
}
// on the same line as the list columns' corners (Finder's insets for this column vary with the window height)
static NSRect cv_preview_corner(NSScrollView *s) {
    NSRect b = s.bounds;
    for (NSView *v in s.superview.subviews) {
        if (v == s || ![NSStringFromClass(v.class) isEqualToString:@"_NSBrowserColumnView"]) continue;
        NSRect r = ((NSRect (*)(id, SEL))objc_msgSend)(v, @selector(columnResizeButtonRect));
        if (!NSIsEmptyRect(r)) { r = [s convertRect:r fromView:v]; return NSMakeRect(NSMaxX(b) - 15, NSMinY(r), 15, NSHeight(r)); }
    }
    NSEdgeInsets in = s.contentInsets;                     // no list column yet: just above the bottom bars
    return NSMakeRect(NSMaxX(b) - 15, s.isFlipped ? NSMaxY(b) - in.bottom - 15 : in.bottom, 15, 15);
}
@interface TPS__NSBrowserColumnView : NSScrollView @end
@implementation TPS__NSBrowserColumnView
- (BOOL)_drawsColumnDividerLine { return cv_ours(self) ? NO : ZKOrig(BOOL); }
- (void)tile {
    ZKOrig(void);
    if (!cv_ours(self) || !cv_preview_column(self)) return;
    NSRect b = self.bounds, c = cv_preview_corner(self); NSEdgeInsets in = self.contentInsets;
    NSRect f = self.isFlipped ? NSMakeRect(NSMaxX(b) - 15, in.top, 15, MAX(0, NSMinY(c) - in.top))
                              : NSMakeRect(NSMaxX(b) - 15, NSMaxY(c), 15, MAX(0, NSMaxY(b) - in.top - NSMaxY(c)));
    if (!NSEqualRects(self.verticalScroller.frame, f)) self.verticalScroller.frame = f;
    static BOOL logged;
    if (!logged) { logged = YES; cv_log([NSString stringWithFormat:@"preview column %@ insets %.0f/%.0f scroller %@ corner %@",
        NSStringFromRect(self.frame), in.top, in.bottom, NSStringFromRect(f), NSStringFromRect(cv_preview_corner(self))]); }
}
- (void)drawRect:(NSRect)r {
    ZKOrig(void, r);
    if (!cv_ours(self)) return;
    NSRect b = ((NSRect (*)(id, SEL))objc_msgSend)(self, @selector(columnResizeButtonRect));
    if (NSIsEmptyRect(b) && cv_preview_column(self)) b = cv_preview_corner(self);
    if (NSIsEmptyRect(b)) return;
    NSDictionary *nearest = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [NSGraphicsContext.currentContext setImageInterpolation:NSImageInterpolationNone];
    [[TPSCarousel pixelArt:@"column-gutter"] drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nearest];
    NSRect c = NSMakeRect(NSMinX(b), self.isFlipped ? NSMaxY(b) - 15 : NSMinY(b), 15, 15);
    [[TPSCarousel pixelArt:@"column-corner"] drawInRect:c fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nearest];
    [NSColor.whiteColor setFill];                          // below it plain column (AppKit's button left a 1-pt gray line there)
    NSRectFill(self.isFlipped ? NSMakeRect(NSMinX(b), NSMaxY(b), 15, MAX(0, NSMaxY(self.bounds) - NSMaxY(b)))
                              : NSMakeRect(NSMinX(b), NSMinY(self.bounds), 15, MAX(0, NSMinY(b) - NSMinY(self.bounds))));
}
@end

@interface TPS_TColumnRowView : NSTableRowView @end
@implementation TPS_TColumnRowView
- (void)drawSelectionInRect:(NSRect)r {
    [cv_rgb(self.emphasized ? 0x3875d7 : 0xd4d4d4) setFill];
    NSRect b = self.bounds;
    NSRectFill(NSMakeRect(0, self.isFlipped ? 0 : b.size.height - kBand, b.size.width, kBand));
}
- (void)layout { ZKOrig(void); cv_style_row(self); }
- (void)setSelected:(BOOL)s { ZKOrig(void, s); cv_style_row(self); }
- (void)setEmphasized:(BOOL)e { ZKOrig(void, e); cv_style_row(self); }
@end

@interface TPS_TColumnCellView : NSTableCellView @end
@implementation TPS_TColumnCellView
- (void)layout {
    ZKOrig(void);
    BOOL flip = self.isFlipped;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    for (NSView *v in self.subviews) {
        if ([v isKindOfClass:NSImageView.class]) v.frame = NSMakeRect(0, flip ? 0 : h - 16, 16, 16);
        else if ([v isKindOfClass:NSTextField.class]) {
            NSTextField *t = (NSTextField *)v;
            if (t.font != cv_font()) t.font = cv_font();
            t.frame = NSMakeRect(21, flip ? 1 : h - 1 - 16, MAX(0, w - 21), 16);
        }
    }
}
@end

// the preview column: SL's pane (columnview.swift) over Finder's, showing the column view's selected item. Only in
// column view — the same controller drives the ⇧⌘P preview pane elsewhere, which SL didn't have.
// the preview column: SL's pane (columnview.swift) becomes the column's document, showing the column view's selected
// item. Only in column view — the same controller drives the ⇧⌘P preview pane elsewhere, which SL didn't have. Once the
// pane replaces Finder's view, that view is out of the hierarchy, so the column and browser are remembered (weakly).
@interface CVPreviewLink : NSObject
@property (weak) NSScrollView *column;
@property (weak) NSBrowser *browser;
@end
@implementation CVPreviewLink @end
static const void *kPreviewLink = &kPreviewLink;

static void cv_preview_refresh(NSViewController *c) {
    @try {
        if (![c respondsToSelector:@selector(inColumnView)] || !((BOOL (*)(id, SEL))objc_msgSend)(c, @selector(inColumnView))) return;
        CVPreviewLink *link = objc_getAssociatedObject(c, kPreviewLink);
        if (!link) { link = [CVPreviewLink new]; objc_setAssociatedObject(c, kPreviewLink, link, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        NSView *host = c.viewIfLoaded;
        if (host.window) {                                   // Finder's view is (back) in a column: learn which
            Class tcv = objc_getClass("TColumnView");
            for (NSView *p = host.superview; p; p = p.superview) {
                if ([NSStringFromClass(p.class) isEqualToString:@"_NSBrowserColumnView"]) link.column = (NSScrollView *)p;
                if (tcv && [p isKindOfClass:tcv]) { link.browser = (NSBrowser *)p; break; }
            }
        }
        NSScrollView *col = link.column; NSBrowser *b = link.browser;
        if (!col || !b) return;
        __weak id wvc = b.delegate;
        NSURL *u = tps_browser_selected_urls(b.delegate).firstObject;
        [TPSCarousel columnPreview:col show:u moreInfo:^{
            id v = wvc; if (v) [NSApp sendAction:NSSelectorFromString(@"cmdShowStaticInfo:") to:v from:nil];   // Finder's Get Info
        }];
    } @catch (NSException *e) { cv_log([NSString stringWithFormat:@"preview EXC %@", e.reason]); }
}
@interface TPS_TColumnPreviewController : NSViewController @end
@implementation TPS_TColumnPreviewController
- (void)configureView { ZKOrig(void); cv_preview_refresh(self); }
@end
// -setTargetInfoNodes: takes a C++ node vector (no header has its type): added with Finder's runtime encoding
static IMP cv_targets_orig;
static void cv_targets_changed(id self, SEL _cmd, const void *nodes) {
    if (cv_targets_orig) ((void (*)(id, SEL, const void *))cv_targets_orig)(self, _cmd, nodes);
    cv_preview_refresh(self);
    __weak id ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ id s = ws; if (s) cv_preview_refresh(s); });   // once it's in the browser
}

void columnview_install(void) {
    Class pc = objc_getClass("TColumnPreviewController");
    Method tm = pc ? class_getInstanceMethod(pc, @selector(setTargetInfoNodes:)) : NULL;
    if (tm) cv_targets_orig = method_setImplementation(tm, (IMP)cv_targets_changed);
    SEL ss = NSSelectorFromString(@"shouldShowScrollBarsForVisibleHeight:");
    Method sm = pc ? class_getInstanceMethod(pc, ss) : NULL;
    if (sm) {                                              // column view: always (SL's slot, idle gradient, corner)
        IMP orig = method_getImplementation(sm);
        method_setImplementation(sm, imp_implementationWithBlock(^BOOL(id me, double h) {
            BOOL col = [me respondsToSelector:@selector(inColumnView)] && ((BOOL (*)(id, SEL))objc_msgSend)(me, @selector(inColumnView));
            return col || ((BOOL (*)(id, SEL, double))orig)(me, ss, h);
        }));
    }
    struct { const char *name; BOOL ok; } r[7] = {
        {"TColumnView", objc_getClass("TColumnView") && ZKSwizzle(TPS_TColumnView, TColumnView)},
        {"TBrowserTableView", objc_getClass("TBrowserTableView") && ZKSwizzle(TPS_TBrowserTableView, TBrowserTableView)},
        {"TColumnRowView", objc_getClass("TColumnRowView") && ZKSwizzle(TPS_TColumnRowView, TColumnRowView)},
        {"TColumnCellView", objc_getClass("TColumnCellView") && ZKSwizzle(TPS_TColumnCellView, TColumnCellView)},
        {"_NSBrowserColumnView", objc_getClass("_NSBrowserColumnView") && ZKSwizzle(TPS__NSBrowserColumnView, _NSBrowserColumnView)},
        {"TColumnViewController", objc_getClass("TColumnViewController") && ZKSwizzle(TPS_TColumnViewController, TColumnViewController)},
        {"TColumnPreviewController", pc && tm && ZKSwizzle(TPS_TColumnPreviewController, TColumnPreviewController)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: column view"];
    for (int i = 0; i < 7; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    cv_log(m);
}
