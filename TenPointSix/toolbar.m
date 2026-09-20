#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "toolbar.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's toolbar in browser windows — no grouping/share/tags items (hidden, so the saved configuration is
// untouched), Finder's own Quick Look item as SL's eye where grouping sat, the action menu as SL's gear, and SL's
// toolbar pill in the titlebar's top-right corner. Art: VM pixels (buttons), CoreUI ArtFile (pill).

static void tl_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL tl_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL tl_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }

// an SL toolbar button: its art per state; the gear pops its item's menu below it
@interface TPSToolbarArtButton : NSButton
@property (copy) NSString *art;
@property (weak) NSToolbarItem *menuItem;
@property (strong) NSPopUpButton *popup;      // Finder's own pop-up (the gear's menu), kept out of sight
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
    NSImage *img = [TPSCarousel pixelArt:[NSString stringWithFormat:@"toolbar-%@-%@", self.art, tl_active(self.window) ? @"active" : @"inactive"]];
    NSRect f = NSMakeRect(floor((NSWidth(self.bounds) - 40) / 2), floor((NSHeight(self.bounds) - 23) / 2), 40, 23);
    [img drawInRect:f fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:(self.isEnabled ? 1 : 0.5) respectFlipped:YES
              hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
    if (self.isHighlighted) {         // ponytail: pressed = the art darkened; no VM capture of SL's pressed buttons yet
        [[NSColor colorWithWhite:0 alpha:0.22] setFill];
        NSRectFillUsingOperation(NSInsetRect(f, 1, 1), NSCompositingOperationSourceAtop);
    }
}
- (void)mouseDown:(NSEvent *)e {
    if (self.popup) {           // Finder's pop-up does the menu (pull-down, its delegate's items) as if it sat here
        self.highlighted = YES;
        [self.popup.cell performClickWithFrame:self.bounds inView:self];
        self.highlighted = NO;
        return;
    }
    NSMenu *m = [self.menuItem respondsToSelector:@selector(menu)] ? [(id)self.menuItem menu] : self.menuItem.menuFormRepresentation.submenu;
    if (!m) return [super mouseDown:e];
    self.highlighted = YES;
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(self.bounds) + 2) inView:self];
    self.highlighted = NO;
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

// SL's set: Quick Look in grouping's place (Finder's own item; the toolbar saves it like any customisation)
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

// ---- SL's toolbar pill: top-right of the title row, shows/hides the toolbar ----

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
    NSRect f = NSMakeRect(NSWidth(bar.bounds) - 28, bar.isFlipped ? 6 : NSHeight(bar.bounds) - 6 - 13, 20, 13);   // SL: 8 pt from the right, 6 under the top
    if (!NSEqualRects(p.frame, f)) p.frame = f;
}
@interface TPS_NSTitlebarView_toolbar : NSView @end
@implementation TPS_NSTitlebarView_toolbar
- (void)layout { ZKOrig(void); tl_pill(self); }
@end

void toolbar_install(void) {
    BOOL c = objc_getClass("TToolbarController") && ZKSwizzle(TPS_TToolbarController, TToolbarController);
    BOOL p = objc_getClass("NSTitlebarView") && ZKSwizzle(TPS_NSTitlebarView_toolbar, NSTitlebarView);
    tl_log([NSString stringWithFormat:@"install: toolbar TToolbarController %@ NSTitlebarView(pill) %@", c ? @"OK" : @"FAILED", p ? @"OK" : @"FAILED"]);
}
