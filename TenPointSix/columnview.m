#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "columnview.h"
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
    @try { if (self.window && self.rowHeight != kRow) [self setRowHeight:kRow]; } @catch (__unused NSException *e) {}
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

void columnview_install(void) {
    struct { const char *name; BOOL ok; } r[4] = {
        {"TColumnView", objc_getClass("TColumnView") && ZKSwizzle(TPS_TColumnView, TColumnView)},
        {"TBrowserTableView", objc_getClass("TBrowserTableView") && ZKSwizzle(TPS_TBrowserTableView, TBrowserTableView)},
        {"TColumnRowView", objc_getClass("TColumnRowView") && ZKSwizzle(TPS_TColumnRowView, TColumnRowView)},
        {"TColumnCellView", objc_getClass("TColumnCellView") && ZKSwizzle(TPS_TColumnCellView, TColumnCellView)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: column view"];
    for (int i = 0; i < 4; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    cv_log(m);
}
