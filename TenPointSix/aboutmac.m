#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sys/sysctl.h>
#import <IOKit/IOKitLib.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"

// SL's About This Mac (loginwindow's AboutThisMac.nib + VM pixels), in System Information's About window: SL's art and
// layout, this Mac's own values. Content 307 x 363, flipped; positions are the VM's, baselines where the ink sits.
static const CGFloat kAboutW = 307, kAboutH = 363, kBar = 16;      // SL's utility window: a 16-px bar over the content

static NSString *am_sysctl(const char *name) {
    size_t n = 0;
    if (sysctlbyname(name, NULL, &n, NULL, 0) || !n) return nil;
    char *b = malloc(n);
    NSString *s = sysctlbyname(name, b, &n, NULL, 0) ? nil : @(b);
    free(b);
    return s;
}
static NSString *am_serial(void) {
    io_service_t e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    if (!e) return nil;
    NSString *s = CFBridgingRelease(IORegistryEntryCreateCFProperty(e, CFSTR("IOPlatformSerialNumber"), kCFAllocatorDefault, 0));
    IOObjectRelease(e);
    return s;
}

@interface TPSAboutView : NSView
@property (weak) id controller;
@property int versionMode;                                       // SL: a click on the version shows the build, then the serial
@property int pressed;                                           // 1 Software Update, 2 More Info, 4 close
@property BOOL hover;                                            // the pointer over the lights
@property int keyState;                                          // 0 the window's, 1 key, 2 not (harness)
@end
@implementation TPSAboutView
- (BOOL)isFlipped { return YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(kAboutW, kBar + kAboutH); }
- (BOOL)isKey { return self.keyState ? self.keyState == 1 : self.window.isKeyWindow; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSString *)versionLine {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *ver = v.patchVersion ? [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion]
                                   : [NSString stringWithFormat:@"%ld.%ld", (long)v.majorVersion, (long)v.minorVersion];
    NSString *build = am_sysctl("kern.osversion"), *serial = am_serial();
    if (self.versionMode == 1 && build) return [@"Build " stringByAppendingString:build];
    if (self.versionMode == 2 && serial) return serial;
    return [@"Version " stringByAppendingString:ver];
}
static void am_text(NSString *s, NSFont *f, NSColor *c, CGFloat x, CGFloat baseline, int align) {   // align -1 right of x, 0 centred on x, 1 from x
    if (!s.length || !f) return;
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: c};
    CGFloat w = [s sizeWithAttributes:a].width;
    [s drawAtPoint:NSMakePoint(align < 0 ? x - w : align == 0 ? round(x - w / 2) : x, baseline - f.ascender) withAttributes:a];
}
static NSRect am_button(int which) { return NSMakeRect(88, which == 1 ? 170 : 288, 131, 23); }   // SL's pill with its shadow
static NSRect am_lights(void) { return NSMakeRect(5, 1, 49, 14); }
// SL's utility bar (VM, key / not key): a highlight row, a 14-row ramp, a dark bottom line; its lights (ArtFile utilwin)
static const uint8_t kBarKey[16] = {226, 206, 204, 202, 199, 196, 192, 189, 186, 183, 179, 176, 173, 170, 168, 81};
static const uint8_t kBarIdle[16] = {244, 237, 236, 234, 232, 231, 229, 228, 226, 224, 223, 221, 219, 218, 217, 153};
- (void)drawBar {
    BOOL key = self.isKey;
    for (int y = 0; y < 16; y++) { CGFloat g = (key ? kBarKey : kBarIdle)[y] / 255.0; [[NSColor colorWithSRGBRed:g green:g blue:g alpha:1] set]; NSRectFill(NSMakeRect(0, y, kAboutW, 1)); }
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    NSString *close = self.pressed == 4 ? @"utl-close-pressed" : self.hover ? @"utl-close-rollover" : key ? @"utl-close" : @"utl-close-nokey";
    NSArray *lights = @[close, @"utl-min-disabled", @"utl-zoom-disabled"];
    for (NSUInteger i = 0; i < 3; i++)
        [[TPSCarousel pixelArt:lights[i]] drawInRect:NSMakeRect(NSMinX(am_lights()) + 18 * i, NSMinY(am_lights()), 13, 14) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    am_text(@"About This Mac", [NSFont fontWithName:@"LucidaGrande" size:11], key ? NSColor.blackColor : [NSColor colorWithWhite:94 / 255.0 alpha:1], kAboutW / 2, 11, 0);
}
- (void)drawRect:(NSRect)r {
    [self drawBar];
    NSAffineTransform *t = [NSAffineTransform transform]; [t translateXBy:0 yBy:kBar]; [t concat];
    [[NSColor colorWithSRGBRed:237 / 255.0 green:237 / 255.0 blue:237 / 255.0 alpha:1] set];
    NSRectFill(NSMakeRect(0, 0, kAboutW, kAboutH));
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [[TPSCarousel pixelArt:@"about-macosx"] drawInRect:NSMakeRect(47, 29, 214, 124) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    NSFont *f10 = [NSFont fontWithName:@"LucidaGrande" size:10], *f11 = [NSFont fontWithName:@"LucidaGrande" size:11];
    NSFont *f12 = [NSFont fontWithName:@"LucidaGrande" size:12], *b11 = [NSFont fontWithName:@"LucidaGrande-Bold" size:11];
    am_text(self.versionLine, f12, [NSColor colorWithWhite:128 / 255.0 alpha:1], kAboutW / 2, 159, 0);
    NSImage *pill = [TPSCarousel pixelArt:@"about-push"];
    for (int b = 1; b <= 2; b++) {
        NSRect p = am_button(b);
        CGFloat W = pill.size.width, H = pill.size.height, L = 20, R = 21;
        [pill drawInRect:NSMakeRect(NSMinX(p), NSMinY(p), L, H) fromRect:NSMakeRect(0, 0, L, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        [pill drawInRect:NSMakeRect(NSMinX(p) + L, NSMinY(p), NSWidth(p) - L - R, H) fromRect:NSMakeRect(L, 0, 1, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        [pill drawInRect:NSMakeRect(NSMaxX(p) - R, NSMinY(p), R, H) fromRect:NSMakeRect(W - R, 0, R, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        if (self.pressed == b) { [[NSColor colorWithWhite:0 alpha:0.18] set]; NSRectFillUsingOperation(NSInsetRect(p, 4, 3), NSCompositingOperationSourceAtop); }
        am_text(b == 1 ? @"Software Update..." : @"More Info...", f11, NSColor.blackColor, 153, NSMinY(p) + 14, 0);
    }
    unsigned long long mem = 0; size_t n = sizeof mem; sysctlbyname("hw.memsize", &mem, &n, NULL, 0);
    NSString *disk = nil; [[NSURL fileURLWithPath:@"/"] getResourceValue:&disk forKey:NSURLVolumeLocalizedNameKey error:nil];
    NSArray *rows = @[@[@"Processor", am_sysctl("machdep.cpu.brand_string") ?: @"—"],
                      @[@"Memory", [NSString stringWithFormat:@"%llu GB RAM", mem >> 30]],
                      @[@"Startup Disk", disk ?: @"—"]];
    for (NSUInteger i = 0; i < rows.count; i++) {
        am_text(rows[i][0], b11, NSColor.blackColor, 113, 219 + 28 * i, -1);
        am_text(rows[i][1], f11, NSColor.blackColor, 123, 219 + 28 * i, 1);
    }
    NSInteger year = [NSCalendar.currentCalendar component:NSCalendarUnitYear fromDate:NSDate.date];
    NSColor *legal = [NSColor colorWithWhite:98 / 255.0 alpha:1];
    am_text([NSString stringWithFormat:@"TM and © 1983–%ld Apple Inc.", (long)year], f10, legal, kAboutW / 2, 333, 0);
    am_text(@"All Rights Reserved.", f10, legal, kAboutW / 2, 346, 0);
}
- (int)hit:(NSEvent *)e {                                                  // 1, 2 buttons, 3 version, 4 close, 5 the bar
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (p.y < kBar) return NSPointInRect(p, NSMakeRect(NSMinX(am_lights()), NSMinY(am_lights()), 13, 14)) ? 4 : 5;
    p.y -= kBar;
    for (int b = 1; b <= 2; b++) if (NSPointInRect(p, NSInsetRect(am_button(b), 3, 2))) return b;
    return NSPointInRect(p, NSMakeRect(20, 147, 267, 16)) ? 3 : 0;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:am_lights() options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { self.hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { self.hover = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)e {
    int h = [self hit:e];
    if (h == 5) { [self.window performWindowDragWithEvent:e]; return; }
    if (h == 3) { self.versionMode = (self.versionMode + 1) % 3; self.needsDisplay = YES; return; }
    if (!h) return;
    self.pressed = h; self.needsDisplay = YES;
    for (NSEvent *ev = e; ev.type != NSEventTypeLeftMouseUp; ) {           // a button tracks the pointer, as SL's does
        ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        int now = [self hit:ev] == h ? h : 0;
        if (now != self.pressed) { self.pressed = now; self.needsDisplay = YES; }
        if (ev.type == NSEventTypeLeftMouseUp) break;
    }
    BOOL fire = self.pressed == h;
    self.pressed = 0; self.needsDisplay = YES;
    if (!fire) return;
    if (h == 4) [self.window close];
    else if (h == 1) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Software-Update-Settings.extension"]];
    else if ([self.controller respondsToSelector:NSSelectorFromString(@"moreInfoAction:")])
        ((void (*)(id, SEL, id))objc_msgSend)(self.controller, NSSelectorFromString(@"moreInfoAction:"), self);
}
- (void)tps_window {                                                     // SL's utility window: our bar, square corners, the shadow
    NSWindow *w = self.window;
    if (!w) return;
    if (w.styleMask != NSWindowStyleMaskBorderless) w.styleMask = NSWindowStyleMaskBorderless;
    w.hasShadow = YES; w.title = @"About This Mac";
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    if (!NSEqualSizes(w.contentView.frame.size, NSMakeSize(kAboutW, kBar + kAboutH))) [w setContentSize:NSMakeSize(kAboutW, kBar + kAboutH)];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *k in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) {
        [nc removeObserver:self name:k object:nil];
        [nc addObserver:self selector:@selector(tps_key:) name:k object:w];
    }
}
- (void)tps_key:(NSNotification *)n { self.needsDisplay = YES; }
- (void)viewDidMoveToWindow {
    [self tps_window];
    dispatch_async(dispatch_get_main_queue(), ^{ [self tps_window]; });   // again after the window's own setup
}
@end

static BOOL am_ours(NSWindow *w) { return [w.contentView isKindOfClass:TPSAboutView.class]; }
@interface TPS_NSWindow_about : NSWindow @end                           // borderless, yet key and closable like SL's panel
@implementation TPS_NSWindow_about
- (BOOL)canBecomeKeyWindow { return am_ours(self) || ZKOrig(BOOL); }
- (BOOL)canBecomeMainWindow { return am_ours(self) || ZKOrig(BOOL); }
- (void)performClose:(id)s { if (am_ours(self)) [self close]; else ZKOrig(void, s); }
@end

@interface TPS_SPAboutViewController : NSViewController @end
@implementation TPS_SPAboutViewController
- (void)loadView {
    ZKOrig(void);
    TPSAboutView *v = [[TPSAboutView alloc] initWithFrame:NSMakeRect(0, 0, kAboutW, kBar + kAboutH)];
    v.controller = self;
    [v.widthAnchor constraintEqualToConstant:kAboutW].active = YES;
    [v.heightAnchor constraintEqualToConstant:kBar + kAboutH].active = YES;
    self.view = v;
}
@end

void aboutmac_install(void) {
    if (objc_getClass("SPAboutViewController")) ZKSwizzle(TPS_SPAboutViewController, SPAboutViewController) && ZKSwizzle(TPS_NSWindow_about, NSWindow);
}
