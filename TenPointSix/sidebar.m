#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "sidebar.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's sidebar in browser windows — SL's 16-pt sidebar icons (CoreTypes / storage kexts, from the SL VM's
// disk), its tint (#dee4ea key, #ededed behind), Lucida rows, uppercase embossed headers, the full-width selection band.

static BOOL sb_ours(NSView *v) { return [tb_kind(v.window) isEqualToString:@"unified"]; }
static BOOL sb_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }
static NSColor *sb_rgb(int r, int g, int b) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1]; }

// SL's icon for a sidebar row, by its title: the standard folders' and volumes' display names, iCloud Drive, Recents,
// Network, this Mac (no Finder nodes: their ownership isn't ours to guess)
static NSMutableDictionary<NSString *, NSString *> *sb_titles, *sb_devices;      // places; disks, this Mac, network
static void sb_build(void) {
    if (!sb_titles) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *home = NSHomeDirectory();
        NSMutableDictionary *m = [NSMutableDictionary dictionary], *d = [NSMutableDictionary dictionary];
        NSDictionary *inHome = @{@"Desktop": @"ToolbarDesktopFolderIcon", @"Documents": @"ToolbarDocumentsFolderIcon", @"Downloads": @"ToolbarDownloadsFolderIcon",
                                 @"Movies": @"ToolbarMovieFolderIcon", @"Music": @"ToolbarMusicFolderIcon", @"Pictures": @"ToolbarPicturesFolderIcon",
                                 @"Public": @"ToolbarPublicFolderIcon", @"Sites": @"ToolbarSitesFolderIcon", @"Library": @"ToolbarLibraryFolderIcon"};
        NSArray *keys = @[NSURLVolumeLocalizedNameKey, NSURLVolumeIsInternalKey, NSURLVolumeIsEjectableKey];
        for (NSURL *v in [fm mountedVolumeURLsIncludingResourceValuesForKeys:keys options:NSVolumeEnumerationSkipHiddenVolumes]) {
            NSDictionary *r = [v resourceValuesForKeys:keys error:nil];
            if (r[NSURLVolumeLocalizedNameKey]) d[r[NSURLVolumeLocalizedNameKey]] = [r[NSURLVolumeIsInternalKey] boolValue] ? @"Internal" : [r[NSURLVolumeIsEjectableKey] boolValue] ? @"Removable" : @"External";
        }
        for (NSString *k in inHome) m[[fm displayNameAtPath:[home stringByAppendingPathComponent:k]]] = inHome[k];
        m[[fm displayNameAtPath:@"/Applications"]] = @"ToolbarAppsFolderIcon";
        m[[fm displayNameAtPath:@"/Applications/Utilities"]] = @"ToolbarUtilitiesFolderIcon";
        m[[fm displayNameAtPath:home]] = @"HomeFolderIcon";
        m[@"iCloud Drive"] = @"iDiskGenericIcon"; m[@"Recents"] = m[@"Recent"] = @"Clock"; d[@"Network"] = @"GenericNetworkIcon";
        if (NSHost.currentHost.localizedName) d[NSHost.currentHost.localizedName] = @"com.apple.macbookpro-15-unibody";
        sb_titles = m; sb_devices = d;
    }
}
static NSString *sb_icon_name(NSString *title, BOOL devices) {      // the section decides a name both lists know ("ricer": home or this Mac)
    if (!title.length) return nil;
    sb_build();
    return (devices ? sb_devices[title] : sb_titles[title]) ?: (devices ? sb_titles[title] : sb_devices[title]);
}
// a section holds disks/this Mac/network if more of its rows are those than places
static BOOL sb_devices_section(NSOutlineView *ov, id group, NSMapTable *memo) {
    NSNumber *m = [memo objectForKey:group ?: NSNull.null];
    if (m) return m.boolValue;
    sb_build();
    NSInteger dev = 0, place = 0;
    for (NSInteger i = 0, n = [ov numberOfChildrenOfItem:group]; i < n; i++) {
        NSTableCellView *c = [ov viewAtColumn:0 row:[ov rowForItem:[ov child:i ofItem:group]] makeIfNecessary:NO];
        NSString *t = [c isKindOfClass:NSTableCellView.class] ? c.textField.stringValue : nil;
        if (!t) continue;
        BOOL inDev = sb_devices[t] != nil, inPlace = sb_titles[t] != nil;
        if (inDev && !inPlace) dev++;
        if (inPlace && !inDev) place++;
    }
    [memo setObject:@(dev > place) forKey:group ?: NSNull.null];
    return dev > place;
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

static void sb_style(NSOutlineView *ov, BOOL redraw) {
    if (!sb_ours(ov)) return;
    BOOL active = sb_active(ov.window);
    NSColor *bg = active ? sb_rgb(0xde, 0xe4, 0xea) : sb_rgb(237, 237, 237);
    if (ov.selectionHighlightStyle != NSTableViewSelectionHighlightStyleNone) ov.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    if (![ov.backgroundColor isEqual:bg]) ov.backgroundColor = bg;
    NSScrollView *sv = ov.enclosingScrollView;
    if (!sv.drawsBackground || ![sv.backgroundColor isEqual:bg]) { sv.drawsBackground = YES; sv.backgroundColor = bg; }
    id<NSOutlineViewDelegate> d = ov.delegate;
    NSMapTable *memo = [NSMapTable strongToStrongObjectsMapTable];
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
            NSString *name = sb_icon_name(cell.textField.stringValue, sb_devices_section(ov, [ov parentForItem:item], memo));
            NSImage *img = name ? [TPSCarousel icon:[@"sb-" stringByAppendingString:name]] : nil;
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
    for (NSString *n in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { sb_titles = nil; sb_devices = nil; }];
    BOOL s = objc_getClass("TSidebarView") && ZKSwizzle(TPS_TSidebarView, TSidebarView);
    BOOL c = objc_getClass("TSidebarItemCell") && ZKSwizzle(TPS_TSidebarItemCell, TSidebarItemCell);
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: sidebar TSidebarView %s TSidebarItemCell %s\n", (long)time(NULL), s ? "OK" : "FAILED", c ? "OK" : "FAILED"); fclose(log); }
}
