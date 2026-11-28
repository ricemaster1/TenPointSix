#import <Cocoa/Cocoa.h>
#import <CoreServices/CoreServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "ZKSwizzle.h"

// SL's Spotlight menu, shown by Spotlight.app (com.apple.Spotlight) in place of its panel. SL (VM, 1x): a 339-wide drop-down
// hung from the magnifier's right edge, straight under the menu bar: the same 31-row blue band as Help's with "Spotlight"
// (Lucida Bold 12, white, shadow) right-aligned to 119 and the capsule field from 130 to 6 short of the edge; results on
// 28-pt rows (a 19-pt SL selection centred in each), the group's name (Lucida 11) right-aligned to 119 on its first row,
// a 16-pt icon at 130, the name (Lucida 13) at 150, a divider at 123 with the item column a shade darker: Show All, Top Hit, Definition, the groups, Spotlight Preferences…
// The results are the Metadata store's (MDQuery, the words as "w*" across every attribute), the definition the dictionary's.

static const CGFloat kSpW = 339, kSpBand = 31, kSpLabelRight = 119, kSpFieldX = 130, kSpFieldGap = 6, kSpRow = 28, kSpHilite = 19,
                     kSpIconX = 130, kSpTextX = 150, kSpBottom = 4, kSpCorner = 5, kSpPerGroup = 5, kSpColumn = 123;
static const CGFloat kSpTextIn = 13;
static NSRect sp_capsule(void) { return NSMakeRect(kSpFieldX, 5, kSpW - kSpFieldX - kSpFieldGap, 22); }
static const CFIndex kSpMost = 200;
static NSRect sp_cc_anchor;                                                               // where Control Center's magnifier is, as it tells us
static NSRunningApplication *sp_prevApp;
static NSRect sp_anchor(void);                                                      // of the store's best, per pass
static const uint8_t kSpBandRows[31][3] = {{100,131,248},{100,131,248},{99,130,248},{98,129,248},{96,128,248},{94,127,248},{92,125,248},{90,124,248},{88,122,247},{86,121,247},
    {84,119,247},{81,117,247},{79,115,247},{76,113,247},{73,111,247},{71,109,247},{68,108,246},{65,106,246},{63,104,246},{59,102,246},{57,100,246},{54,98,246},
    {52,96,246},{49,94,246},{46,92,245},{44,91,245},{41,89,245},{40,88,245},{37,87,245},{36,86,245},{15,70,235}};
static const uint8_t kSpSel[18][3] = {{90,122,238},{100,131,248},{96,128,248},{91,124,247},{87,121,247},{81,117,247},{77,114,247},{72,110,247},
    {69,107,247},{63,104,246},{58,101,246},{53,97,246},{49,94,246},{44,91,245},{41,89,245},{38,87,245},{34,85,245},{16,71,236}};

static NSColor *sp_rgb(const uint8_t *c) { return [NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1]; }
static NSFont *sp_font(NSString *name, CGFloat size) { return [NSFont fontWithName:name size:size] ?: [NSFont systemFontOfSize:size]; }
static NSImage *sp_art(NSString *name) {
    static NSBundle *b;
    if (!b) b = [NSBundle bundleWithPath:@(getenv("TPS_ART_BUNDLE") ?: "/private/var/ammonia/core/tweaks/TenPointSix.bundle")];
    return [b imageForResource:name];
}

typedef NS_ENUM(int, TPSSpKind) { TPSSpShowAll, TPSSpItem, TPSSpDefinition, TPSSpCalc, TPSSpPrefs };
@interface TPSSpRow : NSObject
@property TPSSpKind kind;
@property NSString *title, *category;                                                   // the category only on a group's first row
@property NSImage *icon;
@property NSURL *url;
@property NSString *payload;
@end
@implementation TPSSpRow @end

#pragma mark - the categories (SL's names and order)

static NSArray<NSString *> *sp_order(void) {
    return @[@"Applications", @"System Preferences", @"Documents", @"Folders", @"Mail Messages", @"Contacts", @"Events & To Dos", @"Images",
             @"PDF Documents", @"Webpages", @"Music", @"Movies", @"Fonts", @"Presentations", @"Spreadsheets", @"Developer", @"Messages"];
}
static NSString *sp_category(NSString *type) {                                      // by conformance of the item's own type
    static NSArray *map; static NSMutableDictionary *memo;
    if (!map) map = @[@[@"com.apple.application", @"Applications"], @[@"com.apple.systempreference.prefpane", @"System Preferences"],
                      @[@"com.apple.mail.emlx", @"Mail Messages"], @[@"com.apple.mail.email", @"Mail Messages"], @[@"public.vcard", @"Contacts"],
                      @[@"com.apple.ical.ics", @"Events & To Dos"], @[@"com.adobe.pdf", @"PDF Documents"], @[@"public.image", @"Images"],
                      @[@"public.html", @"Webpages"], @[@"com.apple.webarchive", @"Webpages"], @[@"com.apple.web-internet-location", @"Webpages"],
                      @[@"public.audio", @"Music"], @[@"public.movie", @"Movies"], @[@"public.font", @"Fonts"],
                      @[@"com.apple.iwork.keynote.key", @"Presentations"], @[@"com.microsoft.powerpoint.ppt", @"Presentations"], @[@"org.openxmlformats.presentationml.presentation", @"Presentations"],
                      @[@"com.apple.iwork.numbers.numbers", @"Spreadsheets"], @[@"com.microsoft.excel.xls", @"Spreadsheets"], @[@"org.openxmlformats.spreadsheetml.sheet", @"Spreadsheets"],
                      @[@"public.source-code", @"Developer"], @[@"com.apple.ichat.transcript", @"Messages"], @[@"public.folder", @"Folders"]];
    if (!type) return @"Documents";
    if (!memo) memo = [NSMutableDictionary dictionary];
    NSString *hit = memo[type];
    if (hit) return hit;
    UTType *t = [UTType typeWithIdentifier:type]; hit = @"Documents";
    for (NSArray *m in map) { UTType *u = [UTType typeWithIdentifier:m[0]]; if (u && [t conformsToType:u]) { hit = m[1]; break; } }
    memo[type] = hit;
    return hit;
}

#pragma mark - the field (SL's capsule is the band's; the cell draws only its text and its cancel button)

@interface TPSSpFieldCell : NSSearchFieldCell @end
@implementation TPSSpFieldCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { [self drawInteriorWithFrame:f inView:v]; }
@end
@interface TPSSpField : NSSearchField @end
@implementation TPSSpField
+ (Class)cellClass { return TPSSpFieldCell.class; }
@end

@interface TPSSpPanel : NSPanel @end
@implementation TPSSpPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@class TPSSpotlight;
@interface TPSSpView : NSView
@property (weak) TPSSpotlight *owner;
@end

#pragma mark - the menu

@interface TPSSpotlight : NSObject <NSSearchFieldDelegate, NSWindowDelegate> {
    TPSSpPanel *_panel; TPSSpView *_view; TPSSpField *_field;
    MDQueryRef _query; NSUInteger _generation; NSString *_text;
    NSMutableArray<TPSSpRow *> *_rows; NSInteger _selected;
    BOOL _debug;                                                                         // a harness: shown, never key
}
+ (instancetype)shared;
- (void)showAnchoredTo:(NSRect)anchor;
- (void)toggleAnchoredTo:(NSRect)anchor;
- (void)hide;
- (BOOL)visible;
@property (readonly) NSArray<TPSSpRow *> *rows;
@property (readonly) NSInteger selected;
@property (readonly) NSSearchField *field;
- (void)select:(NSInteger)row;
- (void)activate:(NSInteger)row;
@end

@implementation TPSSpView {
    NSTrackingArea *_tracking;
}
- (BOOL)isFlipped { return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (NSInteger)rowAt:(NSPoint)p {
    if (p.y < kSpBand) return -1;
    NSInteger i = (NSInteger)floor((p.y - kSpBand) / kSpRow);
    return i < (NSInteger)self.owner.rows.count ? i : -1;
}
- (void)mouseMoved:(NSEvent *)e { NSInteger r = [self rowAt:[self convertPoint:e.locationInWindow fromView:nil]]; if (r >= 0) [self.owner select:r]; }
- (void)mouseDown:(NSEvent *)e { if ([self rowAt:[self convertPoint:e.locationInWindow fromView:nil]] < 0) [super mouseDown:e]; }
- (void)mouseUp:(NSEvent *)e { NSInteger r = [self rowAt:[self convertPoint:e.locationInWindow fromView:nil]]; if (r >= 0) [self.owner activate:r]; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds; CGFloat W = NSWidth(b), H = NSHeight(b);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:b xRadius:kSpCorner yRadius:kSpCorner];   // SL's menu: square under the bar, 5-pt corners below
    [shape appendBezierPathWithRect:NSMakeRect(0, 0, W, MIN(H, kSpCorner))];
    [[NSColor colorWithWhite:1 alpha:0.95] setFill]; [shape fill];
    [NSGraphicsContext saveGraphicsState]; [shape addClip];
    for (int i = 0; i < 31 && i < H; i++) { [sp_rgb(kSpBandRows[i]) setFill]; NSRectFill(NSMakeRect(0, i, W, 1)); }
    [[NSColor colorWithWhite:0 alpha:0.02] setFill]; NSRectFillUsingOperation(NSMakeRect(kSpColumn + 1, kSpBand, W - kSpColumn - 1, H - kSpBand), NSCompositingOperationSourceOver);
    [[NSColor colorWithWhite:0 alpha:0.1] setFill]; NSRectFillUsingOperation(NSMakeRect(kSpColumn, kSpBand, 1, H - kSpBand), NSCompositingOperationSourceOver);
    NSRect f = sp_capsule(); CGFloat rad = NSHeight(f) / 2;                              // the capsule: white, grey rim, darker top edge + inner shadow
    NSBezierPath *cap = [NSBezierPath bezierPathWithRoundedRect:f xRadius:rad yRadius:rad];
    [NSColor.whiteColor setFill]; [cap fill];
    [NSGraphicsContext saveGraphicsState]; [cap addClip];
    [[NSColor colorWithWhite:132 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(f), NSMinY(f), NSWidth(f), 1));
    [[NSColor colorWithWhite:216 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(f), NSMinY(f) + 1, NSWidth(f), 1));
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithSRGBRed:182 / 255.0 green:183 / 255.0 blue:186 / 255.0 alpha:1] setStroke];
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(f, 0.5, 0.5) xRadius:rad - 0.5 yRadius:rad - 0.5]; rim.lineWidth = 1; [rim stroke];
    NSShadow *emboss = [NSShadow new]; emboss.shadowOffset = NSMakeSize(0, -1); emboss.shadowColor = [NSColor colorWithWhite:0 alpha:0.5];
    NSMutableParagraphStyle *right = [NSMutableParagraphStyle new]; right.alignment = NSTextAlignmentRight; right.lineBreakMode = NSLineBreakByClipping;
    [@"Spotlight" drawInRect:NSMakeRect(0, 8, kSpLabelRight - 2, 17) withAttributes:@{NSFontAttributeName: sp_font(@"LucidaGrande-Bold", 12), NSForegroundColorAttributeName: NSColor.whiteColor, NSShadowAttributeName: emboss, NSParagraphStyleAttributeName: right}];
    NSMutableParagraphStyle *tail = [NSMutableParagraphStyle new]; tail.lineBreakMode = NSLineBreakByTruncatingTail;
    NSArray<TPSSpRow *> *rows = self.owner.rows; NSInteger sel = self.owner.selected;
    for (NSInteger i = 0; i < (NSInteger)rows.count; i++) {
        TPSSpRow *r = rows[i]; CGFloat top = kSpBand + i * kSpRow; BOOL lit = i == sel;
        if (lit) for (int k = 0; k < (int)kSpHilite; k++) { [sp_rgb(kSpSel[MIN(17, (int)round(k * 17.0 / (kSpHilite - 1)))]) setFill]; NSRectFill(NSMakeRect(0, top + 4 + k, W, 1)); }
        NSColor *ink = lit ? NSColor.whiteColor : NSColor.blackColor;
        if (r.category) [r.category drawInRect:NSMakeRect(0, top + 6, kSpLabelRight - 2, 15) withAttributes:@{NSFontAttributeName: sp_font(@"LucidaGrande", 11), NSForegroundColorAttributeName: lit ? NSColor.whiteColor : [NSColor colorWithWhite:0 alpha:0.7], NSParagraphStyleAttributeName: right}];
        if (r.icon) [r.icon drawInRect:NSMakeRect(kSpIconX, top + 6, 16, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        [r.title drawInRect:NSMakeRect(kSpTextX, top + 5, W - kSpTextX - 8, 17) withAttributes:@{NSFontAttributeName: sp_font(@"LucidaGrande", 13), NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: tail}];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation TPSSpotlight
+ (instancetype)shared { static TPSSpotlight *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [TPSSpotlight new]; }); return s; }
- (NSArray<TPSSpRow *> *)rows { return _rows ?: @[]; }
- (NSInteger)selected { return _selected; }
- (NSSearchField *)field { return _field; }

- (void)build {
    if (_panel) return;
    _rows = [NSMutableArray array]; _selected = -1;
    _panel = [[TPSSpPanel alloc] initWithContentRect:NSMakeRect(0, 0, kSpW, kSpBand) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    _panel.level = NSPopUpMenuWindowLevel; _panel.opaque = NO; _panel.backgroundColor = NSColor.clearColor; _panel.hasShadow = YES;
    _panel.hidesOnDeactivate = NO; _panel.becomesKeyOnlyIfNeeded = NO; _panel.acceptsMouseMovedEvents = YES; _panel.animationBehavior = NSWindowAnimationBehaviorNone;
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient;
    _panel.delegate = self; _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    _view = [[TPSSpView alloc] initWithFrame:_panel.contentView.bounds]; _view.owner = self; _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _panel.contentView = _view;
    NSRect cap = sp_capsule(); NSFont *font = sp_font(@"LucidaGrande", 12); CGFloat lh = ceil(font.ascender - font.descender + font.leading);
    _field = [[TPSSpField alloc] initWithFrame:NSMakeRect(NSMinX(cap) + kSpTextIn - 2, round(NSMidY(cap) - lh / 2), NSWidth(cap) - kSpTextIn + 2, lh)];   // one text line centred on the capsule (a 22-pt field puts its text, editor and caret at the top); the cell pads 2: SL's 13 in
    _field.font = font; _field.focusRingType = NSFocusRingTypeNone; _field.bezeled = NO; _field.drawsBackground = NO;
    _field.placeholderString = @""; _field.delegate = self; _field.sendsSearchStringImmediately = YES; _field.sendsWholeSearchString = NO;
    ((NSSearchFieldCell *)_field.cell).searchButtonCell = nil;
    _field.cell.usesSingleLineMode = YES; _field.cell.scrollable = YES; _field.cell.wraps = NO;   // one centred line: the caret and the editor sit on the text, not the whole 22
    [_view addSubview:_field];
}
- (BOOL)visible { return _panel.isVisible; }
- (void)layoutForRows {
    NSRect f = _panel.frame; CGFloat h = kSpBand + (_rows.count ? _rows.count * kSpRow + kSpBottom : 0), top = NSMaxY(f);
    [_panel setFrame:NSMakeRect(NSMinX(f), top - h, kSpW, h) display:YES];
    _view.needsDisplay = YES;
}
- (void)showAnchoredTo:(NSRect)a {
    [self build];
    CGFloat h = NSHeight(_panel.frame);
    [_panel setFrame:NSMakeRect(NSMaxX(a) - kSpW, NSMinY(a) - h, kSpW, h) display:NO];
    [self layoutForRows];
    if (_debug) { [_panel orderFront:nil]; return; }
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;        // whom the keyboard goes back to (a click on CC's magnifier never made CC front)
    if (front && front.processIdentifier != getpid() && ![front.bundleIdentifier isEqualToString:@"com.apple.controlcenter"]) sp_prevApp = front;
    [_panel makeKeyAndOrderFront:nil];
    SEL steal = NSSelectorFromString(@"_stealKeyFocusWithOptions:");                     // Spotlight's own way to key focus without activating
    if ([NSApp respondsToSelector:steal]) ((int (*)(id, SEL, unsigned))objc_msgSend)(NSApp, steal, 0);
    [_panel makeFirstResponder:_field];
    [_field selectText:nil];
    [self statusItem:YES];
}
- (void)toggleAnchoredTo:(NSRect)a { if (self.visible) [self hide]; else [self showAnchoredTo:a]; }
- (void)hide {
    if (!_panel.isVisible) return;
    [self stopQuery];
    [_panel orderOut:nil];
    [self statusItem:NO];
    SEL back = NSSelectorFromString(@"_releaseKeyFocus");                                 // Spotlight.app's own way to hand the keyboard back to the app that had it
    if ([NSApp respondsToSelector:back]) ((void (*)(id, SEL))objc_msgSend)(NSApp, back);
    if (sp_prevApp && !sp_prevApp.terminated) {                                          // and make sure it is that app, not the process the magnifier's click went to
        if ([NSApp respondsToSelector:@selector(yieldActivationToApplication:)]) [NSApp yieldActivationToApplication:sp_prevApp];
        [sp_prevApp activateWithOptions:0];
    }
}
- (void)statusItem:(BOOL)lit {                                                           // CC's magnifier lit while the menu is down
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.tenpointsix.spotlight.state" object:nil userInfo:@{@"shown": @(lit)} deliverImmediately:YES];
}
- (void)windowDidResignKey:(NSNotification *)n { if (!_debug) [self hide]; }

#pragma mark keys

- (void)select:(NSInteger)row { if (row != _selected && row >= -1 && row < (NSInteger)_rows.count) { _selected = row; _view.needsDisplay = YES; } }
- (void)controlTextDidChange:(NSNotification *)n { [self search:_field.stringValue]; }
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)s {
    if (s == @selector(moveDown:)) { [self select:MIN((NSInteger)_rows.count - 1, _selected + 1)]; return YES; }
    if (s == @selector(moveUp:)) { [self select:MAX(0, _selected - 1)]; return YES; }
    if (s == @selector(insertNewline:)) { [self activate:_selected]; return YES; }
    if (s == @selector(cancelOperation:)) { [self hide]; return YES; }
    return NO;
}
- (void)activate:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_rows.count) return;
    TPSSpRow *r = _rows[row]; NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    switch (r.kind) {
        case TPSSpShowAll: [ws showSearchResultsForQueryString:_text ?: @""]; break;
        case TPSSpPrefs: [ws openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Siri-Settings.extension"]]; break;
        case TPSSpCalc: [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:r.payload forType:NSPasteboardTypeString]; break;
        default: if (r.url) [ws openURL:r.url]; break;
    }
    [self hide];
}

#pragma mark the search

- (void)stopQuery { if (_query) { [NSNotificationCenter.defaultCenter removeObserver:self name:nil object:(__bridge id)_query]; MDQueryStop(_query); CFRelease(_query); _query = NULL; } }
- (void)search:(NSString *)text {
    [self stopQuery];
    _generation++; _text = [text copy];
    NSArray *words = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    [_rows removeAllObjects]; _selected = -1;
    if (!words.count) { [self layoutForRows]; return; }
    [self assemble:@[]];                                                                 // Show All, the definition, the sum: at once; the store's rows follow
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *w in words) [parts addObject:[NSString stringWithFormat:@"(* = \"%@*\"cdw)", [[w stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]]];
    NSString *q = [[parts componentsJoinedByString:@" && "] stringByAppendingString:@" && (kMDItemSupportFileType != \"MDSystemFile\")"];   // SL's menu left the system's own files out
    MDQueryRef mq = MDQueryCreate(NULL, (__bridge CFStringRef)q, NULL, (__bridge CFArrayRef)@[(__bridge id)kMDQueryResultContentRelevance, (__bridge id)kMDItemContentType, (__bridge id)kMDItemDisplayName]);   // sort keys ride with the results: no per-item fetch
    if (!mq) return;
    MDQuerySetSearchScope(mq, (__bridge CFArrayRef)@[(__bridge id)kMDQueryScopeComputer], 0);
    MDQuerySetSortOptionFlagsForAttribute(mq, kMDQueryResultContentRelevance, kMDQueryReverseSortOrderFlag);
    MDQuerySetBatchingParameters(mq, (MDQueryBatchingParams){ 40, 80, 100, 250, 200, 500 });   // counts and milliseconds
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(queryProgress:) name:(__bridge NSString *)kMDQueryProgressNotification object:(__bridge id)mq];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(queryProgress:) name:(__bridge NSString *)kMDQueryDidFinishNotification object:(__bridge id)mq];
    _query = mq;
    if (!MDQueryExecute(mq, 0)) [self stopQuery];
}
static BOOL sp_hidden(NSString *path) {                                                  // the store's copies no one means: cryptexes, caches, temp
    static NSArray *skip;
    if (!skip) skip = @[@"/System/Volumes/Preboot/", @"/System/Cryptexes/", @"/private/var/", @"/System/Volumes/Data/private/var/", @"/Library/Developer/CoreSimulator/",
                        [NSHomeDirectory() stringByAppendingString:@"/Library/Caches/"], [NSHomeDirectory() stringByAppendingString:@"/Library/Containers/"]];
    for (NSString *p in skip) if ([path hasPrefix:p]) return YES;
    return [path containsString:@"/.Trash/"];
}
- (void)queryProgress:(NSNotification *)n {
    if ((__bridge MDQueryRef)n.object != _query) return;
    MDQueryRef mq = _query; MDQueryDisableUpdates(mq);
    CFIndex count = MIN(MDQueryGetResultCount(mq), kSpMost);
    NSMutableArray *found = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (CFIndex i = 0; i < count; i++) {
        MDItemRef it = (MDItemRef)MDQueryGetResultAtIndex(mq, i);
        NSString *path = CFBridgingRelease(MDItemCopyAttribute(it, kMDItemPath));
        if (!path.length || sp_hidden(path)) continue;
        id name = (__bridge id)MDQueryGetAttributeValueOfResultAtIndex(mq, kMDItemDisplayName, i), type = (__bridge id)MDQueryGetAttributeValueOfResultAtIndex(mq, kMDItemContentType, i);
        TPSSpRow *r = [TPSSpRow new]; r.kind = TPSSpItem; r.title = [name isKindOfClass:NSString.class] && [name length] ? name : path.lastPathComponent; r.url = [NSURL fileURLWithPath:path];
        r.payload = sp_category([type isKindOfClass:NSString.class] ? type : nil);
        [found addObject:r];
    }
    MDQueryEnableUpdates(mq);
    [self assemble:found];
}
- (void)assemble:(NSArray<TPSSpRow *> *)found {
    NSMutableArray *rows = [NSMutableArray array]; NSString *text = _text ?: @"";
    TPSSpRow *all = [TPSSpRow new]; all.kind = TPSSpShowAll; all.title = @"Show All"; all.icon = sp_art(@"spotlight-showall"); [rows addObject:all];
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for (TPSSpRow *r in found) { NSMutableArray *g = groups[r.payload] ?: (groups[r.payload] = [NSMutableArray array]); if (g.count < kSpPerGroup) [g addObject:r]; }
    TPSSpRow *top = nil;                                                                 // SL's Top Hit: an application named like the words, else the store's best
    for (TPSSpRow *r in groups[@"Applications"]) if ([[r.title lowercaseString] hasPrefix:[text lowercaseString]]) { top = r; break; }
    if (!top) top = groups[@"Applications"].firstObject ?: found.firstObject;
    if (top) { TPSSpRow *t = [TPSSpRow new]; t.kind = TPSSpItem; t.title = top.title; t.url = top.url; t.category = @"Top Hit"; [rows addObject:t]; }
    NSString *def = text.length > 1 ? CFBridgingRelease(DCSCopyTextDefinition(NULL, (__bridge CFStringRef)text, CFRangeMake(0, (CFIndex)text.length))) : nil;
    if (def.length) {
        NSArray *parts = [def componentsSeparatedByString:@" | "];                      // headword | pronunciation | the senses
        NSString *senses = parts.count >= 3 ? [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@" | "] : parts.lastObject;
        TPSSpRow *d = [TPSSpRow new]; d.kind = TPSSpDefinition; d.category = @"Definition"; d.title = [senses stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        d.url = [NSURL URLWithString:[@"dict://" stringByAppendingString:[text stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: @""]];
        d.icon = [NSWorkspace.sharedWorkspace iconForFile:@"/System/Applications/Dictionary.app"]; [rows addObject:d];
    }
    static NSRegularExpression *arith; if (!arith) arith = [NSRegularExpression regularExpressionWithPattern:@"^[0-9.()\\s]*[0-9.)][\\s]*[-+*/^%][0-9.()\\s+*/^%-]*$" options:0 error:NULL];
    if ([arith numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        @try {
            NSNumber *v = [[NSExpression expressionWithFormat:[text stringByReplacingOccurrencesOfString:@"^" withString:@"**"]] expressionValueWithObject:nil context:nil];
            if ([v isKindOfClass:NSNumber.class]) {
                NSNumberFormatter *nf = [NSNumberFormatter new]; nf.numberStyle = NSNumberFormatterDecimalStyle; nf.maximumFractionDigits = 10; nf.usesGroupingSeparator = NO;
                TPSSpRow *c = [TPSSpRow new]; c.kind = TPSSpCalc; c.category = @"Calculator"; c.payload = [nf stringFromNumber:v]; c.title = [@"= " stringByAppendingString:c.payload];
                c.icon = [NSWorkspace.sharedWorkspace iconForFile:@"/System/Applications/Calculator.app"]; [rows addObject:c];
            }
        } @catch (__unused NSException *e) {}
    }
    for (NSString *cat in sp_order()) {
        BOOL first = YES;
        for (TPSSpRow *r in groups[cat]) { if (first) r.category = cat; first = NO; [rows addObject:r]; }
    }
    NSScreen *scr = _panel.screen ?: NSScreen.mainScreen;                                // no taller than the screen: the last groups go first
    NSUInteger most = (NSUInteger)MAX(3, floor((NSHeight(scr.visibleFrame) - kSpBand - kSpBottom) / kSpRow) - 1);
    if (rows.count > most) [rows removeObjectsInRange:NSMakeRange(most, rows.count - most)];
    TPSSpRow *prefs = [TPSSpRow new]; prefs.kind = TPSSpPrefs; prefs.title = @"Spotlight Preferences…"; [rows addObject:prefs];
    static NSCache<NSString *, NSImage *> *icons; if (!icons) { icons = [NSCache new]; icons.countLimit = 600; }
    for (TPSSpRow *r in rows) if (r.kind == TPSSpItem && !r.icon && r.url.path) {
        NSImage *im = [icons objectForKey:r.url.path] ?: [NSWorkspace.sharedWorkspace iconForFile:r.url.path];
        if (im) { [icons setObject:im forKey:r.url.path]; r.icon = im; }
    }
    _rows = rows;
    if (_selected < 0 || _selected >= (NSInteger)rows.count) _selected = rows.count > 1 ? 1 : 0;
    [self layoutForRows];
}
- (void)setDebug:(BOOL)d { _debug = d; }
@end

#pragma mark - Spotlight.app: its menu is ours

static NSRect sp_anchor(void) {                                                          // CC's magnifier, else Spotlight's own, else the bar's right end
    if (NSWidth(sp_cc_anchor) > 0) return sp_cc_anchor;
    @try {
        id del = NSApp.delegate, mi = [del respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(del, @selector(menuItem)) : nil;
        NSStatusItem *si = [mi respondsToSelector:@selector(statusItem)] ? ((id (*)(id, SEL))objc_msgSend)(mi, @selector(statusItem)) : nil;
        NSRect f = si.button.window.frame;
        if ([si isKindOfClass:NSStatusItem.class] && NSWidth(f) > 0 && NSMinY(f) > 0) return f;
    } @catch (__unused NSException *e) {}
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    return NSMakeRect(NSMaxX(s.frame) - 11 - 28, NSMaxY(s.visibleFrame), 28, NSMaxY(s.frame) - NSMaxY(s.visibleFrame));
}
@interface TPS_SpDelegate : NSObject @end
@implementation TPS_SpDelegate
- (void)toggleSpotlightForScreen:(id)screen { [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
- (void)presentSpotlightWithCompletionHandler:(void (^)(void))done { [TPSSpotlight.shared showAnchoredTo:sp_anchor()]; if (done) done(); }
- (void)dismissSpotlightWithReason:(NSInteger)why { [TPSSpotlight.shared hide]; ZKOrig(void, why); }
- (void)dismissSpotlight { [TPSSpotlight.shared hide]; ZKOrig(void); }
@end
@interface TPS_SpMenuItem : NSObject @end
@implementation TPS_SpMenuItem
- (void)_showWindow:(BOOL)a menu:(BOOL)m { [TPSSpotlight.shared showAnchoredTo:sp_anchor()]; }
- (void)_toggle:(BOOL)a menu:(BOOL)m { [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
- (void)_toggleAfterSwitchingToScreen:(id)s forceShow:(BOOL)force menu:(BOOL)m { if (force) [TPSSpotlight.shared showAnchoredTo:sp_anchor()]; else [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
- (BOOL)isWindowShowing { return TPSSpotlight.shared.visible; }
@end

#pragma mark - the bar: SL's magnifier is Control Center's (right of the clock); Spotlight's own item stays out of the bar

static NSRect sp_anchor(void);                                                               // where CC's magnifier is, as it tells us
static char kSpOwn;                                                                      // Spotlight's own magnifier: kept out of the bar for good
@interface TPS_SpStatusItemClass : NSObject @end
@implementation TPS_SpStatusItemClass
+ (id)_itemInStatusBar:(id)bar withLength:(CGFloat)len withPriority:(NSInteger)pri systemInsertOrder:(NSInteger)order {
    NSStatusItem *it = ZKOrig(id, bar, len, pri, order);
    if ([it isKindOfClass:NSStatusItem.class]) { objc_setAssociatedObject(it, &kSpOwn, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); it.visible = NO; it.length = 0; }
    return it;
}
- (void)setVisible:(BOOL)on { ZKOrig(void, objc_getAssociatedObject(self, &kSpOwn) ? NO : on); }
- (void)setLength:(CGFloat)len { ZKOrig(void, objc_getAssociatedObject(self, &kSpOwn) ? 0 : len); }
@end
@interface TPSSpBridge : NSObject @end
@implementation TPSSpBridge
- (NSRect)rect:(NSDictionary *)u { return NSMakeRect([u[@"x"] doubleValue], [u[@"y"] doubleValue], [u[@"w"] doubleValue], [u[@"h"] doubleValue]); }
- (void)anchor:(NSNotification *)n { sp_cc_anchor = [self rect:n.userInfo]; }
- (void)toggle:(NSNotification *)n { sp_cc_anchor = [self rect:n.userInfo]; [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
@end

void spotlight_install(void) {
    if (!objc_getClass("SPAppDelegate") || !objc_getClass("SPSpotlightMenuItem")) { NSLog(@"tpsspotlight: Spotlight's classes missing, not hooking"); return; }
    @try { ZKSwizzle(TPS_SpDelegate, SPAppDelegate); ZKSwizzle(TPS_SpMenuItem, SPSpotlightMenuItem); ZKSwizzle(TPS_SpStatusItemClass, NSStatusItem); }
    @catch (NSException *e) { NSLog(@"tpsspotlight: install threw %@: %@", e.name, e.reason); return; }
    static TPSSpBridge *bridge; bridge = [TPSSpBridge new];
    [NSDistributedNotificationCenter.defaultCenter addObserver:bridge selector:@selector(anchor:) name:@"com.tenpointsix.spotlight.anchor" object:nil];
    [NSDistributedNotificationCenter.defaultCenter addObserver:bridge selector:@selector(toggle:) name:@"com.tenpointsix.spotlight.toggle" object:nil];
    NSLog(@"tpsspotlight: hooked (SL's menu for Spotlight)");
}

// a harness: the menu at the main screen's top right, never key, with a query
void spotlight_debug_show(const char *query) {
    [TPSSpotlight.shared setDebug:YES];
    [TPSSpotlight.shared showAnchoredTo:sp_anchor()];
    TPSSpotlight.shared.field.stringValue = @(query ?: "");
    [TPSSpotlight.shared search:@(query ?: "")];
}
