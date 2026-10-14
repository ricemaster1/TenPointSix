#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <stdio.h>
#import <time.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "quicklook.h"

// TenPointSix: SL's Quick Look panel. The HUD is VM pixels (solved over two backdrops: it's translucent), with SL's 19-pt
// title bar (the ×, a centred Lucida 11 title), the fullscreen arrows at the bottom and the grip; Sequoia's top-left
// buttons and its share / Open-with controls are gone. The generic preview (icon + name, kind, size, date) takes SL's
// layout and Lucida. Fullscreen stays Sequoia's for now: everything steps aside while the panel is full screen.

static const CGFloat kTitle = 19;

static void ql_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld quicklook: %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static BOOL ql_panel(NSWindow *w) {
    static Class c;
    if (!c) c = objc_getClass("QLPreviewPanel");
    return c && [w isKindOfClass:c] && !(w.styleMask & NSWindowStyleMaskFullScreen);
}
static BOOL ql_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }

static NSString *ql_title(NSWindow *w) {
    id item = [w respondsToSelector:@selector(currentPreviewItem)] ? ((id (*)(id, SEL))objc_msgSend)(w, @selector(currentPreviewItem)) : nil;
    SEL ts = NSSelectorFromString(@"previewItemTitle"), us = NSSelectorFromString(@"previewItemURL");
    NSString *t = [item respondsToSelector:ts] ? ((id (*)(id, SEL))objc_msgSend)(item, ts) : nil;
    if (!t.length && [item respondsToSelector:us]) t = [((id (*)(id, SEL))objc_msgSend)(item, us) lastPathComponent];
    return t.length ? t : w.title;
}

@interface TPSQLHUD : NSView @property BOOL strip; @end
@implementation TPSQLHUD
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {                                 // SL's inactive panel (another window key): a dark title bar, grey title
    for (NSString *n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
        if (self.window) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyChanged:) name:n object:self.window];
    }
}
- (void)keyChanged:(NSNotification *)n { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    BOOL key = self.window.isKeyWindow;
    NSImage *hud = [TPSCarousel pixelArt:key ? @"qlhud" : @"qlhud-inactive"];
    if (!hud) return;
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    CGFloat W = NSWidth(self.bounds), H = NSHeight(self.bounds);
    CGFloat cw[3] = {8, 1, 8}, sx[3] = {0, 8, 9}, dx[3] = {0, 8, W - 8}, dw[3] = {8, W - 16, 8};
    CGFloat rh[3] = {20, 1, 6}, sy[3] = {0, 20, 21}, dy[3] = {0, 20, H - 6}, dh[3] = {20, H - 26, 6};
    for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++)
        [hud drawInRect:NSMakeRect(dx[k], dy[i], dw[k], dh[i]) fromRect:NSMakeRect(sx[k], 27 - sy[i] - rh[i], cw[k], rh[i])
              operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nn];
    if (self.strip) {                                          // a document's control strip under its page: SL's 40
        [[NSColor colorWithSRGBRed:40 / 255.0 green:40 / 255.0 blue:40 / 255.0 alpha:0.85] setFill];
        NSRectFillUsingOperation(NSMakeRect(1, H - 45, W - 2, 39), NSCompositingOperationCopy);
    }
    [[TPSCarousel pixelArt:@"qlclose"] drawInRect:NSMakeRect(5, 3, 13, 13) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    NSString *t = ql_title(self.window);
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:11];
    if (!t.length || !f) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingMiddle;
    ps.alignment = NSTextAlignmentCenter;
    NSColor *ink = key ? NSColor.whiteColor : [NSColor colorWithSRGBRed:176 / 255.0 green:176 / 255.0 blue:176 / 255.0 alpha:1];
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: ps};
    CGFloat tw = MIN(ceil([t sizeWithAttributes:a].width), W - 2 * 24);
    [t drawWithRect:NSMakeRect(floor((W - tw) / 2), 14, tw, 14) options:0 attributes:a];      // baseline 14 under the top (caps 6..13)
}
@end

@interface TPSQLGrip : NSView @end                          // over the content: a document's page doesn't hide it
@implementation TPSQLGrip
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    [[TPSCarousel pixelArt:@"qlgrip"] drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
                                           hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

@interface TPS_QLTextScrollView : NSScrollView @end
static NSView *ql_find(NSView *v, const char *cls) {
    if (ql_is(v, cls)) return v;
    for (NSView *s in v.subviews) { NSView *f = ql_find(s, cls); if (f) return f; }
    return nil;
}

// a text document: SL's white page, Monaco 10 in black (14-pt lines, 8-space tabs, 5 in), SL's scroller, no overlay border
static char kTextKey;
static void ql_text(NSScrollView *sv) {
    NSTextView *tv = [sv.documentView isKindOfClass:NSTextView.class] ? sv.documentView : nil;
    NSTextStorage *ts = tv.textStorage;
    NSFont *f = [NSFont fontWithName:@"Monaco" size:10];
    for (NSView *v in sv.superview.subviews) if (ql_is(v, "QLOverlayBorderView") && v.alphaValue > 0) v.alphaValue = 0;   // QL adds and shows it late
    SEL cr = NSSelectorFromString(@"_cornerRadius"), scr = NSSelectorFromString(@"_setCornerRadius:");             // SL's page is square (AppKit
    if ([sv respondsToSelector:cr] && ((double (*)(id, SEL))objc_msgSend)(sv, cr) > 0) ((void (*)(id, SEL, double))objc_msgSend)(sv, scr, 0);   // re-applies the view's own)
    if (sv.layer.cornerRadius > 0) sv.layer.cornerRadius = 0;
    if (!tv || !f || [objc_getAssociatedObject(sv, &kTextKey) unsignedIntegerValue] == ts.length + 1) return;
    objc_setAssociatedObject(sv, &kTextKey, @(ts.length + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (NSView *v in sv.subviews) if (ql_is(v, "_NSScrollViewContentBackgroundView")) v.hidden = YES;
    sv.drawsBackground = YES; sv.backgroundColor = NSColor.whiteColor;
    tv.drawsBackground = YES; tv.backgroundColor = NSColor.whiteColor;
    [TPSCarousel adoptLegacyScrollers:sv];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.tabStops = @[]; ps.defaultTabInterval = 48; ps.lineHeightMultiple = 1.012695;  // → SL's 14-pt lines (TextKit 2: 13·m + 0.835 for Monaco 10; a lower max height is ignored)
    tv.textContainer.lineFragmentPadding = 5;
    tv.textContainerInset = NSMakeSize(0, tv.textContainerInset.height);       // text 5 in from the page's edge
    if (ts.length) {
        [ts beginEditing];
        [ts addAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.blackColor, NSParagraphStyleAttributeName: ps} range:NSMakeRange(0, ts.length)];
        [ts endEditing];
    }
    tv.typingAttributes = @{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.blackColor, NSParagraphStyleAttributeName: ps};
}
// the panel's furniture, put in once and swapped out while the panel is full screen
static char kOrigKey, kCloseKey, kFullKey, kGripKey;
static NSButton *ql_button(NSView *bar, SEL action) {
    for (NSView *v in bar.subviews) if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).action == action && ql_is(v, "QLPreviewWindowButton")) return (NSButton *)v;
    return nil;
}
static void ql_constraints(NSView *box, NSView *bar, NSView *content, BOOL sl, BOOL doc) {
    NSMutableDictionary *orig = objc_getAssociatedObject(box, &kOrigKey);
    if (!orig) { orig = [NSMutableDictionary dictionary]; objc_setAssociatedObject(box, &kOrigKey, orig, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    NSMutableArray *cs = [NSMutableArray array];
    for (NSLayoutConstraint *c in box.constraints) if (c.firstItem == bar || c.secondItem == bar || c.firstItem == content || c.secondItem == content) [cs addObject:c];
    for (NSLayoutConstraint *c in bar.constraints) if (c.firstItem == bar && c.firstAttribute == NSLayoutAttributeHeight && !c.secondItem) [cs addObject:c];
    for (NSLayoutConstraint *c in cs) {
        NSValue *k = [NSValue valueWithNonretainedObject:c];
        if (!orig[k]) orig[k] = @(c.constant);
        NSLayoutAttribute at = c.firstItem == content ? c.firstAttribute : c.secondItem == content ? c.secondAttribute : NSLayoutAttributeNotAnAttribute;
        BOOL side = at == NSLayoutAttributeLeading || at == NSLayoutAttributeTrailing || at == NSLayoutAttributeLeft || at == NSLayoutAttributeRight;
        CGFloat sl_ = c.firstAttribute == NSLayoutAttributeHeight && c.firstItem == bar ? kTitle             // a document: its page inside the
                    : at == NSLayoutAttributeBottom && doc ? 45 : side && doc ? 1 : 0;                       // HUD's borders, over SL's 45-pt strip
        CGFloat want = sl ? sl_ : [orig[k] doubleValue];
        if (c.constant != want) c.constant = want;
    }
}
// Sequoia's buttons, controls and title out of the title bar (it shows them again as items change); back for full screen
static char kHiddenKey, kOursKey;
static void ql_bar(NSView *bar, BOOL sl) {
    NSHashTable *hid = objc_getAssociatedObject(bar, &kHiddenKey);
    if (!hid) { hid = [NSHashTable weakObjectsHashTable]; objc_setAssociatedObject(bar, &kHiddenKey, hid, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    if (!sl) { for (NSView *v in hid) v.hidden = NO; [hid removeAllObjects]; return; }
    for (NSView *v in bar.subviews)
        if (!v.hidden && !objc_getAssociatedObject(v, &kOursKey)) { v.hidden = YES; [hid addObject:v]; }   // its left-aligned title too: ours is centred
}
static void ql_style(NSView *bg) {
    NSWindow *w = bg.window;
    BOOL sl = ql_panel(w);
    if (!w || (!sl && !objc_getAssociatedObject(bg, &kOrigKey))) return;
    TPSQLHUD *hud = nil;
    NSView *box = nil;
    for (NSView *v in bg.subviews) { if ([v isKindOfClass:TPSQLHUD.class]) hud = (TPSQLHUD *)v; else if (!box) box = v; }
    NSView *bar = nil, *content = nil;
    for (NSView *v in box.subviews) { if (ql_is(v, "QLPreviewTitleBarView")) bar = v; else if (!content && ![v isKindOfClass:NSButton.class]) content = v; }
    if (!box || !bar || !content) return;
    objc_setAssociatedObject(bg, &kOrigKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!hud) {
        hud = [[TPSQLHUD alloc] initWithFrame:bg.bounds];
        hud.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [bg addSubview:hud positioned:NSWindowBelow relativeTo:nil];
    }
    hud.hidden = !sl;
    if (!NSEqualRects(hud.frame, bg.bounds)) hud.frame = bg.bounds;
    hud.needsDisplay = YES;
    static NSImage *clear;
    if (!clear) { clear = [NSImage imageWithSize:NSMakeSize(1, 1) flipped:NO drawingHandler:^BOOL(NSRect r) { return YES; }]; }
    NSVisualEffectView *vev = [bg isKindOfClass:NSVisualEffectView.class] ? (NSVisualEffectView *)bg : nil;
    if (vev && (vev.maskImage == clear) != sl) vev.maskImage = sl ? clear : nil;
    NSScrollView *text = (NSScrollView *)ql_find(content, "QLTextScrollView");
    BOOL doc = text != nil;
    static BOOL textHooked;                                     // the text display bundle loads on demand: hook its scroll view once it's here
    if (doc && !textHooked) { textHooked = YES; ql_log([NSString stringWithFormat:@"text scroll view %@", ZKSwizzle(TPS_QLTextScrollView, QLTextScrollView) ? @"OK" : @"FAILED"]); }
    if (sl && doc) ql_text(text);
    hud.strip = sl && doc;
    ql_constraints(box, bar, content, sl, doc);
    NSButton *close = ql_button(bar, @selector(close)), *full = ql_button(bar, @selector(enterFullscreen:));
    ql_bar(bar, sl);
    NSButton *hit = objc_getAssociatedObject(bg, &kCloseKey);
    if (!hit && close) {
        hit = [[NSButton alloc] initWithFrame:NSZeroRect];
        hit.transparent = YES;
        hit.target = close; hit.action = @selector(performClick:);
        objc_setAssociatedObject(hit, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [bar addSubview:hit];
        objc_setAssociatedObject(bg, &kCloseKey, hit, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    hit.hidden = !sl;
    hit.frame = bar.isFlipped ? NSMakeRect(5, 3, 13, 13) : NSMakeRect(5, NSHeight(bar.bounds) - 16, 13, 13);
    NSButton *fs = objc_getAssociatedObject(bg, &kFullKey);
    if (!fs && full) {
        fs = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 29, 27)];
        fs.bordered = NO; fs.title = @""; fs.imagePosition = NSImageOnly; fs.imageScaling = NSImageScaleNone;
        fs.image = [TPSCarousel pixelArt:@"qlfullscreen"];
        [fs setButtonType:NSButtonTypeMomentaryChange];
        fs.target = full; fs.action = @selector(performClick:);
        fs.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | (box.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
        [box addSubview:fs positioned:NSWindowAbove relativeTo:nil];
        objc_setAssociatedObject(bg, &kFullKey, fs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    fs.hidden = !sl;
    NSRect want = NSMakeRect(floor((NSWidth(box.bounds) - 29) / 2) + 1, box.isFlipped ? NSHeight(box.bounds) - 9 - 27 : 9, 29, 27);
    if (!NSEqualRects(fs.frame, want)) fs.frame = want;
    if (box.subviews.lastObject != fs) [box addSubview:fs positioned:NSWindowAbove relativeTo:nil];
    TPSQLGrip *grip = objc_getAssociatedObject(bg, &kGripKey);
    if (!grip) {
        grip = [[TPSQLGrip alloc] initWithFrame:NSZeroRect];
        grip.autoresizingMask = NSViewMinXMargin | (box.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
        [box addSubview:grip positioned:NSWindowBelow relativeTo:fs];
        objc_setAssociatedObject(bg, &kGripKey, grip, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    grip.hidden = !sl;
    want = NSMakeRect(NSWidth(box.bounds) - 15, box.isFlipped ? NSHeight(box.bounds) - 15 : 5, 10, 10);   // 5 in from the corner
    if (!NSEqualRects(grip.frame, want)) grip.frame = want;
    content.wantsLayer = YES;                                   // a document's page takes the HUD's rounded bottom corners
    content.layer.maskedCorners = content.isFlipped ? kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner : kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    content.layer.cornerRadius = sl && !doc ? 5 : 0;
    content.layer.masksToBounds = sl && !doc;
    [w invalidateShadow];
}

@interface TPS_QLPreviewBackgroundView : NSVisualEffectView @end
@implementation TPS_QLPreviewBackgroundView
- (void)layout { ZKOrig(void); ql_style(self); }
@end

@implementation TPS_QLTextScrollView
- (void)layout { ZKOrig(void); if (ql_panel(self.window)) ql_text(self); }
- (void)tile {
    ZKOrig(void);
    if (!ql_panel(self.window)) return;
    ql_text(self);
    NSView *bg = self.window.contentView.superview.subviews.firstObject;
    if (ql_is(bg, "QLPreviewBackgroundView")) dispatch_async(dispatch_get_main_queue(), ^{ ql_style(bg); });   // the strip
}
@end

@interface TPS_QLPreviewTitleBarView : NSStackView @end
@implementation TPS_QLPreviewTitleBarView
- (void)layout { ZKOrig(void); if (objc_getAssociatedObject(self, &kHiddenKey)) ql_bar(self, ql_panel(self.window)); }
@end

@interface TPS_QLPreviewPanel : NSPanel @end
@implementation TPS_QLPreviewPanel
- (void)setStyleMask:(NSWindowStyleMask)m {                 // in and out of full screen
    ZKOrig(void, m);
    NSView *bg = self.contentView.superview.subviews.firstObject;
    if (ql_is(bg, "QLPreviewBackgroundView")) ql_style(bg);
}
@end

// ---- the generic preview: SL's icon at 256 (36, 23 into the content), its text 20 after in Lucida (bold 20 / 14) ----
// QL lays the layer out before it's in a window, so its display bundle (its document's preview view is the panel's) says
static char kSLKey;
static NSWindow *ql_layer_window(CALayer *l) {
    for (CALayer *s = l; s; s = s.superlayer) if ([s.delegate isKindOfClass:NSView.class]) return ((NSView *)s.delegate).window;
    return nil;
}
static CALayer *ql_ivar(id o, const char *name) { Ivar iv = class_getInstanceVariable(object_getClass(o), name); return iv ? object_getIvar(o, iv) : nil; }
static BOOL ql_layer_sl(CALayer *l) {
    NSWindow *w = ql_layer_window(l);
    return [objc_getAssociatedObject(l, &kSLKey) boolValue] && (!w || ql_panel(w));
}
static BOOL ql_bundle_sl(id bundle) {
    id owner = [bundle respondsToSelector:@selector(owner)] ? ((id (*)(id, SEL))objc_msgSend)(bundle, @selector(owner)) : nil;   // a QLPreviewDocument
    NSView *view = [owner respondsToSelector:@selector(previewView)] ? ((id (*)(id, SEL))objc_msgSend)(owner, @selector(previewView)) : nil;
    BOOL sl = ql_is(view, "QLPanelPreviewView") && (!view.window || ql_panel(view.window));
    CALayer *l = ql_ivar(bundle, "_imageAndTextLayer");
    if (l) objc_setAssociatedObject(l, &kSLKey, @(sl), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return sl;
}
static void ql_generic_layout(CALayer *l) {
    CALayer *box = ql_ivar(l, "_imageLayerContainer"), *text = ql_ivar(l, "_textLayer");
    CGFloat H = NSHeight(l.bounds);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    box.frame = CGRectMake(36, H - 23 - 256, 256, 256);
    if (text) {
        CGFloat tw = MAX(0, NSWidth(l.bounds) - 311 - 15), th = NSHeight(text.frame);
        SEL fit = NSSelectorFromString(@"sizeToFitInSize:");
        if ([text respondsToSelector:fit]) th = ceil(((CGSize (*)(id, SEL, CGSize))objc_msgSend)(text, fit, CGSizeMake(tw, 1e4)).height);
        text.frame = CGRectMake(311, H - 22.16 - th, tw, th);              // SL's baselines: name 41, then 42 / 33 / 33
    }
    [CATransaction commit];
    NSView *bg = ql_layer_window(l).contentView.superview.subviews.firstObject;
    for (NSView *v in bg.subviews) if ([v isKindOfClass:TPSQLHUD.class]) v.needsDisplay = YES;    // the title follows the item
}
static NSDictionary *ql_attrs(NSDictionary *a, BOOL title) {
    NSMutableDictionary *m = a.mutableCopy ?: [NSMutableDictionary dictionary];
    NSFont *f = [NSFont fontWithName:title ? @"LucidaGrande-Bold" : @"LucidaGrande" size:title ? 20 : 14];
    if (f) m[NSFontAttributeName] = f;
    return m;
}
// QL builds the paragraphs itself: with SL's fonts in (the panel's text only), SL's spacing and white
static NSAttributedString *ql_sl_spacing(NSAttributedString *a) {
    NSMutableAttributedString *m = a.mutableCopy;
    NSRange all = NSMakeRange(0, m.length);
    [m addAttribute:NSForegroundColorAttributeName value:[NSColor colorWithSRGBRed:236 / 255.0 green:236 / 255.0 blue:236 / 255.0 alpha:1] range:all];
    __block int i = 0;
    [m.string enumerateSubstringsInRange:all options:NSStringEnumerationByParagraphs | NSStringEnumerationSubstringNotRequired
                              usingBlock:^(NSString *s, NSRange r, NSRange er, BOOL *stop) {
        NSMutableParagraphStyle *ps = [([m attribute:NSParagraphStyleAttributeName atIndex:er.location effectiveRange:NULL] ?: NSParagraphStyle.defaultParagraphStyle) mutableCopy];
        ps.paragraphSpacing = i++ ? 16 : 23.75;
        [m addAttribute:NSParagraphStyleAttributeName value:ps range:er];
    }];
    return m;
}

@interface TPS_QLCustomTextLayer : CALayer @end
@implementation TPS_QLCustomTextLayer
- (void)setAttributedText:(NSAttributedString *)a {
    NSFont *f = a.length ? [a attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
    ZKOrig(void, [f.fontName isEqualToString:@"LucidaGrande-Bold"] && f.pointSize == 20 ? ql_sl_spacing(a) : a);
}
@end

@interface TPS_QLImageAndTextDisplayBundle : NSObject @end
@implementation TPS_QLImageAndTextDisplayBundle
- (NSDictionary *)titleAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, YES) : a; }
- (NSDictionary *)subTitleAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, NO) : a; }
- (NSDictionary *)labelAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, NO) : a; }
- (NSDictionary *)valueAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, NO) : a; }
- (id)sizingConstraints { ql_bundle_sl(self); return ZKOrig(id); }
- (void)updateText {
    if (ql_bundle_sl(self)) {                                  // SL's white on the HUD: the generic preview in dark (other previews keep their page)
        NSView *v = (NSView *)ql_ivar(self, "_imageAndTextView");
        NSAppearance *dark = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        if ([v isKindOfClass:NSView.class] && v.appearance != dark) v.appearance = dark;
    }
    ZKOrig(void);
    if (ql_bundle_sl(self)) ql_generic_layout(ql_ivar(self, "_imageAndTextLayer"));
}
- (void)set_QLBundleAppearance:(NSAppearance *)a { ZKOrig(void, ql_bundle_sl(self) ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] : a); }
- (void)imageAndTextViewFrameChanged:(id)n { ZKOrig(void, n); if (ql_bundle_sl(self)) ql_generic_layout(ql_ivar(self, "_imageAndTextLayer")); }
@end

@interface TPS_QLImageAndTextLayer : CALayer @end
@implementation TPS_QLImageAndTextLayer
- (void)layoutSublayers { ZKOrig(void); if (ql_layer_sl(self)) ql_generic_layout(self); }
- (CGSize)optimalSize { return ql_layer_sl(self) ? CGSizeMake(627 - 10, 364 - 43) : ZKOrig(CGSize); }  // SL's 627 x 364 less Sequoia's chrome (it adds 10 x 43)
@end

void quicklook_install(void) {
    void *h = dlopen("/System/Library/Frameworks/Quartz.framework/Frameworks/QuickLookUI.framework/QuickLookUI", RTLD_LAZY);
    BOOL bg = objc_getClass("QLPreviewBackgroundView") && ZKSwizzle(TPS_QLPreviewBackgroundView, QLPreviewBackgroundView);
    BOOL panel = objc_getClass("QLPreviewPanel") && ZKSwizzle(TPS_QLPreviewPanel, QLPreviewPanel);
    BOOL layer = objc_getClass("QLImageAndTextLayer") && ZKSwizzle(TPS_QLImageAndTextLayer, QLImageAndTextLayer);
    BOOL bar = objc_getClass("QLPreviewTitleBarView") && ZKSwizzle(TPS_QLPreviewTitleBarView, QLPreviewTitleBarView);
    BOOL bundle = objc_getClass("QLImageAndTextDisplayBundle") && ZKSwizzle(TPS_QLImageAndTextDisplayBundle, QLImageAndTextDisplayBundle)
               && objc_getClass("QLCustomTextLayer") && ZKSwizzle(TPS_QLCustomTextLayer, QLCustomTextLayer);
    ql_log([NSString stringWithFormat:@"install: QuickLookUI %s, background %@ panel %@ titlebar %@ generic %@ bundle %@", h ? "loaded" : dlerror(), bg ? @"OK" : @"FAILED",
            panel ? @"OK" : @"FAILED", bar ? @"OK" : @"FAILED", layer ? @"OK" : @"FAILED", bundle ? @"OK" : @"FAILED"]);
}
