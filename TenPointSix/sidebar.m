#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "imagekit.h"
#import "sidebar.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's sidebar in browser windows — SL's 16-pt sidebar icons (CoreTypes / storage kexts, from the SL VM's
// disk), its tint (#dee4ea key, #ededed behind), Lucida rows, uppercase embossed headers, the full-width selection band.

static BOOL sb_ours(NSView *v) { return [tb_kind(v.window) isEqualToString:@"unified"]; }
static BOOL sb_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }
static NSColor *sb_rgb(int r, int g, int b) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1]; }

// SL's icon for a sidebar target
static NSString *sb_icon_name(NSURL *u, NSString *title) {
    if (u.isFileURL) {
        NSString *p = u.path.stringByStandardizingPath, *home = NSHomeDirectory();
        if ([p isEqualToString:home]) return @"HomeFolderIcon";
        NSDictionary *inHome = @{@"Desktop": @"ToolbarDesktopFolderIcon", @"Documents": @"ToolbarDocumentsFolderIcon", @"Downloads": @"ToolbarDownloadsFolderIcon",
                                 @"Movies": @"ToolbarMovieFolderIcon", @"Music": @"ToolbarMusicFolderIcon", @"Pictures": @"ToolbarPicturesFolderIcon",
                                 @"Public": @"ToolbarPublicFolderIcon", @"Sites": @"ToolbarSitesFolderIcon", @"Library": @"ToolbarLibraryFolderIcon"};
        if ([p.stringByDeletingLastPathComponent isEqualToString:home] && inHome[p.lastPathComponent]) return inHome[p.lastPathComponent];
        if ([p isEqualToString:@"/Applications"] || [p isEqualToString:@"/System/Applications"]) return @"ToolbarAppsFolderIcon";
        if ([p hasSuffix:@"/Applications/Utilities"]) return @"ToolbarUtilitiesFolderIcon";
        if ([p hasSuffix:@"/Library/Mobile Documents/com~apple~CloudDocs"]) return @"iDiskGenericIcon";
        NSNumber *vol = nil, *internal = nil, *ejectable = nil;
        [u getResourceValue:&vol forKey:NSURLIsVolumeKey error:nil];
        if (vol.boolValue) {
            [u getResourceValue:&internal forKey:NSURLVolumeIsInternalKey error:nil];
            [u getResourceValue:&ejectable forKey:NSURLVolumeIsEjectableKey error:nil];
            return internal.boolValue ? @"Internal" : ejectable.boolValue ? @"Removable" : @"External";
        }
        return nil;
    }
    NSString *s = u.absoluteString.lowercaseString;
    if ([s containsString:@"recent"] || [title isEqualToString:@"Recents"] || [title isEqualToString:@"Recent"]) return @"Clock";
    if ([s containsString:@"network"] || [title isEqualToString:@"Network"]) return @"GenericNetworkIcon";
    if ([title isEqualToString:NSHost.currentHost.localizedName]) return @"com.apple.macbookpro-15-unibody";
    return nil;
}

static void sb_text(NSTextField *t, NSString *font, NSColor *color, NSShadow *shadow) {
    if (!t) return;
    if (![t.font.fontName isEqualToString:font]) t.font = [NSFont fontWithName:font size:11];
    if (![t.textColor isEqual:color]) t.textColor = color;
    if (!(t.shadow == shadow || [t.shadow.shadowColor isEqual:shadow.shadowColor])) t.shadow = shadow;
}
static NSShadow *sb_shadow(CGFloat white, CGFloat alpha) {
    NSShadow *s = [NSShadow new];
    s.shadowOffset = NSMakeSize(0, -1); s.shadowBlurRadius = 0; s.shadowColor = [NSColor colorWithWhite:white alpha:alpha];
    return s;
}

// the selected row's band: SL's 20-row gradient across the whole sidebar
@interface TPSSidebarBand : NSView @end
@implementation TPSSidebarBand
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    NSImage *img = [TPSCarousel pixelArt:sb_active(self.window) ? @"sidebar-selection-active" : @"sidebar-selection-inactive"];
    [img drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

// any other folder: its own icon (the icon pack's SL icon), one 16-pt copy per path so the pass stays idempotent
static NSImage *sb_file_icon(NSString *path) {
    static NSMutableDictionary<NSString *, NSImage *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSImage *i = cache[path];
    if (!i) { i = [[NSWorkspace.sharedWorkspace iconForFile:path] copy]; i.size = NSMakeSize(16, 16); i.template = NO; cache[path] = i; }
    return i;
}

static void sb_style(NSOutlineView *ov, BOOL redraw) {
    if (!sb_ours(ov)) return;
    BOOL active = sb_active(ov.window);
    NSColor *bg = active ? sb_rgb(0xde, 0xe4, 0xea) : sb_rgb(237, 237, 237);
    if (ov.selectionHighlightStyle != NSTableViewSelectionHighlightStyleNone) ov.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    if (![ov.backgroundColor isEqual:bg]) ov.backgroundColor = bg;
    NSScrollView *sv = ov.enclosingScrollView;
    if (!sv.drawsBackground || ![sv.backgroundColor isEqual:bg]) { sv.drawsBackground = YES; sv.backgroundColor = bg; }
    id<NSOutlineViewDelegate> d = ov.delegate;
    BOOL canGroup = [d respondsToSelector:@selector(outlineView:isGroupItem:)];
    [ov enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) {
        id item = [ov itemAtRow:row];
        NSTableCellView *cell = [rv viewAtColumn:0];
        if (![cell isKindOfClass:NSTableCellView.class]) return;
        if (canGroup && [d outlineView:ov isGroupItem:item]) {
            NSTextField *t = cell.textField;
            NSString *up = t.stringValue.uppercaseString;
            if (t && ![t.stringValue isEqualToString:up]) t.stringValue = up;
            sb_text(t, @"LucidaGrande-Bold", active ? sb_rgb(0x73, 0x81, 0x92) : sb_rgb(97, 97, 97), sb_shadow(1, active ? 0.39 : 0.33));
            return;
        }
        BOOL sel = rv.isSelected;
        TPSSidebarBand *band = nil;
        for (NSView *v in rv.subviews) if ([v isKindOfClass:TPSSidebarBand.class]) band = (TPSSidebarBand *)v;
        if (sel && !band) { band = [[TPSSidebarBand alloc] initWithFrame:NSZeroRect]; [rv addSubview:band positioned:NSWindowBelow relativeTo:nil]; }
        if (band) {
            NSRect f = [rv convertRect:NSMakeRect(0, NSMinY([ov rectOfRow:row]), NSWidth(ov.bounds), 20) fromView:ov];
            f.origin.y = NSMinY(rv.bounds) + floor((NSHeight(rv.bounds) - 20) / 2);
            if (!NSEqualRects(band.frame, f)) band.frame = f;
            if (band.hidden == sel) band.hidden = !sel;
            if (redraw) band.needsDisplay = YES;
        }
        sb_text(cell.textField, sel ? @"LucidaGrande-Bold" : @"LucidaGrande", sel ? NSColor.whiteColor : NSColor.blackColor, sel ? sb_shadow(0, 0.35) : nil);
        if (cell.imageView) {
            NSURL *u = tps_url_for_sidebar_item(item);
            NSString *name = sb_icon_name(u, cell.textField.stringValue);
            NSImage *img = name ? [TPSCarousel icon:[@"sb-" stringByAppendingString:name]] : u.isFileURL ? sb_file_icon(u.path) : nil;
            if (img && cell.imageView.image != img) { cell.imageView.image = img; cell.imageView.contentTintColor = nil; }
        }
    }];
}

@interface TPS_TSidebarView : NSOutlineView @end
@implementation TPS_TSidebarView
- (void)layout { ZKOrig(void); sb_style(self, NO); }
- (void)viewWillDraw { sb_style(self, NO); ZKOrig(void); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *n in @[NSOutlineViewSelectionDidChangeNotification, NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification,
                          NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification, NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification])
        [nc removeObserver:self name:n object:nil];
    if (!self.window) return;
    __weak NSOutlineView *ov = self;
    void (^restyle)(NSNotification *) = ^(NSNotification *n) { NSOutlineView *o = ov; if (o) { sb_style(o, YES); o.needsDisplay = YES; } };
    [nc addObserverForName:NSOutlineViewSelectionDidChangeNotification object:self queue:nil usingBlock:restyle];
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [nc addObserverForName:n object:self.window queue:nil usingBlock:restyle];
    for (NSString *n in @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification]) [nc addObserverForName:n object:nil queue:nil usingBlock:restyle];
}
@end

// Finder refreshes a row's name and icon itself: put SL's back straight after
@interface TPS_TSidebarItemCell : NSTableCellView @end
@implementation TPS_TSidebarItemCell
- (void)updateNameAndIcon {
    ZKOrig(void);
    NSView *v = self.superview;
    while (v && ![v isKindOfClass:NSOutlineView.class]) v = v.superview;
    if (v) dispatch_async(dispatch_get_main_queue(), ^{ sb_style((NSOutlineView *)v, NO); });
}
@end

void sidebar_install(void) {
    BOOL s = objc_getClass("TSidebarView") && ZKSwizzle(TPS_TSidebarView, TSidebarView);
    BOOL c = objc_getClass("TSidebarItemCell") && ZKSwizzle(TPS_TSidebarItemCell, TSidebarItemCell);
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: sidebar TSidebarView %s TSidebarItemCell %s\n", (long)time(NULL), s ? "OK" : "FAILED", c ? "OK" : "FAILED"); fclose(log); }
}
