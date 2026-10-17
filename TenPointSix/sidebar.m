#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "tpsfinder.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's sidebar in browser windows, on Finder's own outline: SL's metrics (20-pt rows, 20-pt headers with
// 5 pt above every section but the first, icon at x 23, text at x 43), its 16-pt icons (from the SL VM's disk), uppercase
// embossed headers with SL's source-list triangle (it works Finder's own show/hide), the tint (#dee4ea main, #ededed
// behind) and the selected row's band (blue key, pale blue main-not-key, grey behind) with white bold text.

static const CGFloat kRow = 20, kGroupGap = 5, kIconX = 23, kTextX = 41, kHeaderTextX = 18, kLabelTop = 1.5;   // label cells start text 1.5 pt down

static BOOL sb_window(NSWindow *w) { return [tb_kind(w) isEqualToString:@"unified"]; }
static BOOL sb_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static NSColor *sb_rgb(int r, int g, int b) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1]; }
static NSString *sb_state(NSWindow *w) {
    if (!NSApp.isActive || !w.isMainWindow) return @"inactive";
    return w.isKeyWindow ? @"active" : @"mainnokey";
}
static NSOutlineView *sb_outline(NSView *v) {
    for (; v; v = v.superview) if (sb_is(v, "TSidebarView")) return (NSOutlineView *)v;
    return nil;
}
static NSShadow *sb_shadow(CGFloat white, CGFloat alpha) {
    NSShadow *s = [NSShadow new];
    s.shadowOffset = NSMakeSize(0, -1); s.shadowBlurRadius = 0; s.shadowColor = [NSColor colorWithWhite:white alpha:alpha];
    return s;
}
static void sb_text(NSTextField *t, NSString *font, NSColor *color, NSShadow *shadow) {
    if (!t) return;
    if (![t.font.fontName isEqualToString:font]) t.font = [NSFont fontWithName:font size:11];
    if (![t.textColor isEqual:color]) t.textColor = color;
    if (!(t.shadow == shadow || [t.shadow.shadowColor isEqual:shadow.shadowColor])) t.shadow = shadow;
}

// ---- icons: SL's for Finder's own; Finder's symbol decides names two places share ("ricer": home or this Mac) ----

static NSMutableDictionary<NSString *, NSString *> *sb_places, *sb_devices;
static void sb_build(void) {
    if (sb_places) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *home = NSHomeDirectory();
    NSMutableDictionary *p = [NSMutableDictionary dictionary], *d = [NSMutableDictionary dictionary];
    NSDictionary *inHome = @{@"Desktop": @"ToolbarDesktopFolderIcon", @"Documents": @"ToolbarDocumentsFolderIcon", @"Downloads": @"ToolbarDownloadsFolderIcon",
                             @"Movies": @"ToolbarMovieFolderIcon", @"Music": @"ToolbarMusicFolderIcon", @"Pictures": @"ToolbarPicturesFolderIcon",
                             @"Public": @"ToolbarPublicFolderIcon", @"Sites": @"ToolbarSitesFolderIcon", @"Library": @"ToolbarLibraryFolderIcon"};
    for (NSString *k in inHome) p[[fm displayNameAtPath:[home stringByAppendingPathComponent:k]]] = inHome[k];
    p[[fm displayNameAtPath:@"/Applications"]] = @"ToolbarAppsFolderIcon";
    p[[fm displayNameAtPath:@"/Applications/Utilities"]] = @"ToolbarUtilitiesFolderIcon";
    p[[fm displayNameAtPath:home]] = @"HomeFolderIcon";
    p[@"iCloud Drive"] = @"iDiskGenericIcon"; p[@"Recents"] = p[@"Recent"] = @"Clock";
    NSArray *keys = @[NSURLVolumeLocalizedNameKey, NSURLVolumeIsInternalKey, NSURLVolumeIsEjectableKey];
    for (NSURL *v in [fm mountedVolumeURLsIncludingResourceValuesForKeys:keys options:NSVolumeEnumerationSkipHiddenVolumes]) {
        NSDictionary *r = [v resourceValuesForKeys:keys error:nil];
        if (r[NSURLVolumeLocalizedNameKey]) d[r[NSURLVolumeLocalizedNameKey]] = [r[NSURLVolumeIsInternalKey] boolValue] ? @"Internal" : [r[NSURLVolumeIsEjectableKey] boolValue] ? @"Removable" : @"External";
    }
    d[@"Network"] = @"GenericNetworkIcon";
    if (NSHost.currentHost.localizedName) d[NSHost.currentHost.localizedName] = @"com.apple.macbookpro-15-unibody";
    sb_places = p; sb_devices = d;
}
static NSString *sb_symbol(NSImage *img) {
    @try { return [[img.representations.firstObject valueForKey:@"_vectorGlyph"] valueForKey:@"_name"]; }
    @catch (__unused NSException *e) { return nil; }
}
static NSString *sb_icon_name(NSString *title, NSString *symbol) {
    sb_build();
    NSString *s = symbol.lowercaseString;
    if (s) {
        for (NSString *k in @[@"laptop", @"desktopcomputer", @"macbook", @"macmini", @"macpro", @"imac", @"display", @"pc"])
            if ([s containsString:k]) return @"com.apple.macbookpro-15-unibody";
        if ([s hasPrefix:@"house"]) return @"HomeFolderIcon";
        if ([s hasPrefix:@"network"] || [s hasPrefix:@"globe"]) return @"GenericNetworkIcon";
        if ([s hasPrefix:@"clock"]) return @"Clock";
        if ([s hasPrefix:@"icloud"]) return @"iDiskGenericIcon";
        if ([s hasPrefix:@"externaldrive"]) return @"External";
        if ([s hasPrefix:@"internaldrive"]) return @"Internal";
        if ([s hasPrefix:@"opticaldisc"]) return @"CD";
    }
    return sb_places[title] ?: sb_devices[title];
}

static char kMineKey, kSymbolKey;
static BOOL sb_ours(NSImage *img) { return [objc_getAssociatedObject(img, &kMineKey) boolValue]; }
static NSImage *sb_icon(NSString *name) {
    NSImage *i = [TPSCarousel icon:[@"sb-" stringByAppendingString:name]];
    if (i && !sb_ours(i)) objc_setAssociatedObject(i, &kMineKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return i;
}
static void sb_apply_icon(NSTableCellView *cell) {
    NSImageView *iv = cell.imageView;
    if (!iv || !sb_window(cell.window)) return;
    NSString *name = sb_icon_name(cell.textField.stringValue, objc_getAssociatedObject(cell, &kSymbolKey));
    NSImage *img = name ? sb_icon(name) : nil;
    if (img && iv.image != img) { iv.image = img; iv.contentTintColor = nil; }
}

// Finder sets a row's icon itself (sometimes later, async): SL's goes in instead, Finder's symbol kept for ties
@interface TPS_TImageView_sidebar : NSImageView @end
@implementation TPS_TImageView_sidebar
- (void)setImage:(NSImage *)img {
    NSTableCellView *cell = (NSTableCellView *)self.superview;
    if (img && !sb_ours(img) && sb_is(cell, "TSidebarItemCell") && cell.imageView == self) {
        NSString *sym = sb_symbol(img);
        objc_setAssociatedObject(cell, &kSymbolKey, sym, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSString *name = !self.window || sb_window(self.window) ? sb_icon_name(cell.textField.stringValue, sym) : nil;
        NSImage *sl = name ? sb_icon(name) : nil;
        if (sl) { ZKOrig(void, sl); self.contentTintColor = nil; return; }
    }
    ZKOrig(void, img);
}
@end

// ---- rows ----

// SL's source-list triangle at the header's left; it works Finder's own show/hide
@interface TPSSidebarTriangle : NSButton @property (weak) NSButton *finderToggle; @end
@implementation TPSSidebarTriangle
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)drawRect:(NSRect)r {
    NSOutlineView *ov = sb_outline(self);
    NSInteger row = ov ? [ov rowForView:self] : -1;
    BOOL open = row >= 0 && [ov isItemExpanded:[ov itemAtRow:row]];
    NSString *art = [NSString stringWithFormat:@"sidebar-tri-%@%@", open ? @"open" : @"close", self.isHighlighted ? @"-pressed" : @""];
    [[TPSCarousel pixelArt:art] drawInRect:NSMakeRect(0, 0, 13, 13) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
                                     hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
- (void)toggle:(id)sender {
    NSButton *t = self.finderToggle;
    if (t.action) [NSApp sendAction:t.action to:t.target from:t];        // it's hidden: performClick: would ignore it
    else { NSOutlineView *ov = sb_outline(self); id item = [ov itemAtRow:[ov rowForView:self]];
           if ([ov isItemExpanded:item]) [ov.animator collapseItem:item]; else [ov.animator expandItem:item]; }
    self.needsDisplay = YES;
}
@end

// the selected row's band: SL's 20-row gradient across the whole sidebar
@interface TPSSidebarBand : NSView @end
@implementation TPSSidebarBand
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    [[TPSCarousel pixelArt:[@"sidebar-selection-" stringByAppendingString:sb_state(self.window)]] drawInRect:self.bounds fromRect:NSZeroRect
        operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

static void sb_cell_geometry(NSTableCellView *cell);
static BOOL sb_group_row(NSTableRowView *rv, NSOutlineView *ov) {
    NSInteger row = [ov rowForView:rv];
    id<NSOutlineViewDelegate> d = ov.delegate;
    return row >= 0 && [d respondsToSelector:@selector(outlineView:isGroupItem:)] && [d outlineView:ov isGroupItem:[ov itemAtRow:row]];
}

static void sb_style_row(NSTableRowView *rv) {
    NSOutlineView *ov = sb_outline(rv.superview);
    if (!ov || !sb_window(rv.window)) return;
    NSString *state = sb_state(rv.window);
    BOOL main = ![state isEqualToString:@"inactive"];
    CGFloat H = NSHeight(rv.bounds);
    if (sb_group_row(rv, ov)) {
        CGFloat off = H - kRow;                                                           // the gap SL leaves above later sections
        NSTextField *t = nil; NSButton *toggle = nil; TPSSidebarTriangle *tri = nil;
        for (NSView *v in rv.subviews) {
            if ([v isKindOfClass:TPSSidebarTriangle.class]) tri = (TPSSidebarTriangle *)v;
            else if ([v isKindOfClass:NSTextField.class]) t = (NSTextField *)v;
            else if ([v isKindOfClass:NSButton.class]) toggle = (NSButton *)v;
        }
        if (toggle && toggle.alphaValue > 0) toggle.alphaValue = 0;                    // Finder's hover chevron: SL shows the triangle
        if (!tri) {
            tri = [[TPSSidebarTriangle alloc] initWithFrame:NSZeroRect];
            tri.bordered = NO; tri.title = @""; tri.target = tri; tri.action = @selector(toggle:);
            [rv addSubview:tri];
        }
        tri.finderToggle = toggle;
        NSRect trf = NSMakeRect(6, rv.isFlipped ? off + 5 : H - off - 5 - 13, 13, 13);
        if (!NSEqualRects(tri.frame, trf)) tri.frame = trf;
        tri.needsDisplay = YES;
        if (t) {
            NSString *up = t.stringValue.uppercaseString;
            if (![t.stringValue isEqualToString:up]) t.stringValue = up;
            sb_text(t, @"LucidaGrande-Bold", main ? sb_rgb(0x73, 0x81, 0x92) : sb_rgb(97, 97, 97), sb_shadow(1, main ? 0.39 : 0.33));
            NSFont *f = t.font;
            CGFloat h = ceil(f.ascender - f.descender) + 1, y = off + 8 + f.capHeight - f.ascender - kLabelTop;   // SL: caps 8 under the row top
            NSRect r = NSMakeRect(kHeaderTextX, rv.isFlipped ? y : H - y - h, NSWidth(rv.bounds) - kHeaderTextX - 4, h);
            if (!NSEqualRects(t.frame, r)) t.frame = r;
        }
        return;
    }
    BOOL sel = rv.isSelected;
    TPSSidebarBand *band = nil;
    for (NSView *v in rv.subviews) {
        if ([v isKindOfClass:TPSSidebarBand.class]) band = (TPSSidebarBand *)v;
        else if ([v isKindOfClass:NSButton.class] && !v.hidden) v.hidden = YES;      // AppKit's disclosure on expandable items (AirDrop, Recents, cloud drives): SL has none
    }
    if (sel && !band) { band = [[TPSSidebarBand alloc] initWithFrame:NSZeroRect]; [rv addSubview:band positioned:NSWindowBelow relativeTo:nil]; }
    if (band) {
        CGFloat x = [rv convertPoint:NSZeroPoint fromView:ov].x;
        NSRect bf = NSMakeRect(x, 0, NSWidth(ov.bounds), H);
        if (!NSEqualRects(band.frame, bf)) band.frame = bf;
        if (band.hidden == sel) band.hidden = !sel;
        band.needsDisplay = YES;
    }
    NSTableCellView *cell = [rv viewAtColumn:0];
    if (![cell isKindOfClass:NSTableCellView.class]) return;
    sb_text(cell.textField, sel ? @"LucidaGrande-Bold" : @"LucidaGrande", sel ? NSColor.whiteColor : NSColor.blackColor, sel ? sb_shadow(0, 0.35) : nil);
    if (sb_is(cell, "TSidebarItemCell")) sb_cell_geometry(cell);
}

@interface TPS_NSTableRowView_sidebar : NSTableRowView @end
@implementation TPS_NSTableRowView_sidebar
- (void)layout { ZKOrig(void); if (sb_is(self.superview, "TSidebarView")) sb_style_row(self); }
- (void)setSelected:(BOOL)s { ZKOrig(void, s); if (sb_is(self.superview, "TSidebarView")) sb_style_row(self); }
- (void)didAddSubview:(NSView *)v {              // the row's cell arrives after its first layout
    ZKOrig(void, v);
    if (sb_is(self.superview, "TSidebarView") && ![v isKindOfClass:TPSSidebarBand.class] && ![v isKindOfClass:TPSSidebarTriangle.class]) sb_style_row(self);
}
@end

// item cells: SL's columns — icon x 23 two points down a 20-pt row, text x 43 with caps 6 down
static BOOL sb_cell_rects(NSView *cell, NSRect *icon, NSRect *text) {
    NSOutlineView *ov = sb_outline(cell);
    if (!ov || !sb_window(cell.window)) return NO;
    CGFloat x0 = [cell convertPoint:NSZeroPoint toView:ov].x, H = NSHeight(cell.bounds), pad = floor((H - kRow) / 2);
    *icon = NSMakeRect(kIconX - x0, cell.isFlipped ? pad + 2 : H - pad - 2 - 16, 16, 16);
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:11];
    CGFloat h = ceil(f.ascender - f.descender) + 1, y = pad + 6 + f.capHeight - f.ascender - kLabelTop;
    *text = NSMakeRect(kTextX - x0, cell.isFlipped ? y : H - y - h, NSWidth(cell.bounds) - (kTextX - x0), h);
    return YES;
}
static void sb_cell_geometry(NSTableCellView *cell) {
    NSRect i, t;
    if (!sb_cell_rects(cell, &i, &t)) return;
    if (cell.imageView && !NSEqualRects(cell.imageView.frame, i)) cell.imageView.frame = i;
    if (cell.textField && !NSEqualRects(cell.textField.frame, t)) cell.textField.frame = t;
    sb_apply_icon(cell);
}
@interface TPS_TSidebarItemCell : NSTableCellView @end
@implementation TPS_TSidebarItemCell
- (void)updateNameAndIcon { ZKOrig(void); sb_apply_icon(self); }
- (void)layout { ZKOrig(void); sb_cell_geometry(self); }
- (void)viewDidMoveToWindow { ZKOrig(void); sb_cell_geometry(self); }
- (void)viewWillDraw { ZKOrig(void); sb_cell_geometry(self); }     // AppKit sizes source-list icons by row size (20 pt) right before drawing
// where AppKit's own cell layout (and Finder's) puts the icon and the name: SL's columns
- (NSRect)_imageViewFrame { NSRect i, t; return sb_cell_rects(self, &i, &t) ? i : ZKOrig(NSRect); }
- (NSRect)_textFieldFrame { NSRect i, t; return sb_cell_rects(self, &i, &t) ? t : ZKOrig(NSRect); }
- (NSRect)imageRectForBounds:(NSRect)b { NSRect i, t; return sb_cell_rects(self, &i, &t) ? i : ZKOrig(NSRect, b); }
- (NSRect)titleRectForBounds:(NSRect)b { NSRect i, t; return sb_cell_rects(self, &i, &t) ? t : ZKOrig(NSRect, b); }
@end

// the outline: SL's tint, no AppKit selection (the band is ours), fixed row heights
static void sb_outline_style(NSOutlineView *ov) {
    if (!sb_window(ov.window)) return;
    NSColor *bg = [sb_state(ov.window) isEqualToString:@"inactive"] ? sb_rgb(237, 237, 237) : sb_rgb(0xde, 0xe4, 0xea);
    if (ov.selectionHighlightStyle != NSTableViewSelectionHighlightStyleNone) ov.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    if (ov.usesAutomaticRowHeights) ov.usesAutomaticRowHeights = NO;
    if (![ov.backgroundColor isEqual:bg]) ov.backgroundColor = bg;
    NSScrollView *sv = ov.enclosingScrollView;
    if (!sv.drawsBackground || ![sv.backgroundColor isEqual:bg]) { sv.drawsBackground = YES; sv.backgroundColor = bg; }
    [ov enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }];
}

@interface TPS_TSidebarView : NSOutlineView @end
@implementation TPS_TSidebarView
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    NSArray *win = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    NSArray *app = @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification];
    for (NSString *n in [win arrayByAddingObjectsFromArray:app]) [nc removeObserver:self name:n object:nil];
    if (!self.window) return;
    for (NSString *n in win) [nc addObserver:self selector:@selector(tps_restyle) name:n object:self.window];
    for (NSString *n in app) [nc addObserver:self selector:@selector(tps_restyle) name:n object:nil];
    sb_outline_style(self);
}
- (void)tps_restyle { sb_outline_style(self); }
- (void)layout { ZKOrig(void); [self enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }]; }
@end

static CGFloat sb_height(id self, SEL _cmd, NSOutlineView *ov, id item) {
    if (!sb_window(ov.window)) return ov.rowHeight > 0 ? ov.rowHeight : kRow;
    BOOL group = [self respondsToSelector:@selector(outlineView:isGroupItem:)] && [self outlineView:ov isGroupItem:item];
    return group && [ov childIndexForItem:item] > 0 ? kRow + kGroupGap : kRow;
}

void sidebar_install(void) {
    BOOL v = objc_getClass("TSidebarView") && ZKSwizzle(TPS_TSidebarView, TSidebarView);
    BOOL c = objc_getClass("TSidebarItemCell") && ZKSwizzle(TPS_TSidebarItemCell, TSidebarItemCell);
    BOOL i = objc_getClass("TImageView") && ZKSwizzle(TPS_TImageView_sidebar, TImageView);
    BOOL r = ZKSwizzle(TPS_NSTableRowView_sidebar, NSTableRowView);
    Class vc = objc_getClass("TSidebarViewController");
    SEL hs = @selector(outlineView:heightOfRowByItem:);
    BOOL h = vc && !class_getInstanceMethod(vc, hs) && class_addMethod(vc, hs, (IMP)sb_height, "d32@0:8@16@24");
    // a row is fully populated when the delegate hears of it (rows are built lazily while drawing): style it then
    SEL as = @selector(outlineView:didAddRowView:forRow:);
    Method am = vc ? class_getInstanceMethod(vc, as) : NULL;
    BOOL a = NO;
    if (am) {
        IMP o = method_getImplementation(am);
        method_setImplementation(am, imp_implementationWithBlock(^(id me, NSOutlineView *ov, NSTableRowView *rv, NSInteger row) {
            ((void (*)(id, SEL, id, id, NSInteger))o)(me, as, ov, rv, row); sb_style_row(rv); }));
        a = YES;
    } else if (vc) a = class_addMethod(vc, as, imp_implementationWithBlock(^(id me, NSOutlineView *ov, NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }), "v40@0:8@16@24q32");
    for (NSString *n in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { sb_places = nil; sb_devices = nil; }];
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: sidebar TSidebarView %s TSidebarItemCell %s TImageView %s NSTableRowView %s heights %s rows-added %s\n", (long)time(NULL),
                       v ? "OK" : "FAILED", c ? "OK" : "FAILED", i ? "OK" : "FAILED", r ? "OK" : "FAILED", h ? "OK" : "FAILED", a ? "OK" : "FAILED"); fclose(log); }
}
