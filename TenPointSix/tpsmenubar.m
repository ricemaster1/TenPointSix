// TenPointSix menu bar (separate dylib for now): SL's opaque bar. The bar's backing layers live in each app
// (-[NSMenuBarRepresentation _rootBackingView], schm1dt's route), so no WindowServer injection is needed.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>

static void mb_log(NSString *s) { NSLog(@"tpsmenubar %@", s); }      // the unified log: sandboxed apps can't write /tmp

// SL's bar as SL draws it (VM pixels; CoreUI stored no finished bitmap): 22 rows — white, a fade 251 → 214, the 76 line —
// scaled to Sequoia's strip (the notch makes it ~37 pt), as if SL had drawn it that tall
static const uint8_t kSLBar[22] = {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 251, 246, 242, 238, 233, 229, 224, 219, 214, 76};
static CGFloat mb_k(CGFloat H) { return MAX(1, H / 22); }                      // SL 22 pt → the strip
static id mb_bar(CGFloat pt, CGFloat scale) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%g@%g", pt, scale];
    if (cache[key]) return cache[key];
    int h = (int)round(MAX(pt, 1) * MAX(1, round(scale)));
    uint8_t *px = malloc((size_t)h * 4);
    for (int y = 0; y < h; y++) { uint8_t v = kSLBar[MIN(21, y * 22 / h)]; px[y * 4] = px[y * 4 + 1] = px[y * 4 + 2] = v; px[y * 4 + 3] = 255; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, 1, h, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c); CGColorSpaceRelease(cs); free(px);
    cache[key] = (__bridge_transfer id)img;
    return cache[key];
}
static CGFloat mb_H(void) { return NSStatusBar.systemStatusBar.thickness ?: 22; }
static NSImage *mb_art(NSString *name) {
    static NSBundle *b;
    if (!b) b = [NSBundle bundleWithPath:@"/private/var/ammonia/core/tweaks/TenPointSix.bundle"];
    return [b imageForResource:name];
}

static BOOL mb_hook(Class cls, SEL sel, const char *types, id block, IMP *orig) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), types)) { mb_log([NSString stringWithFormat:@"skip %s %s (%s)", class_getName(cls), sel_getName(sel), m ? method_getTypeEncoding(m) : "missing"]); return NO; }
    if (orig) *orig = method_getImplementation(m);
    if (!class_addMethod(cls, sel, imp_implementationWithBlock(block), types)) method_setImplementation(m, imp_implementationWithBlock(block));
    return YES;
}

static void mb_paint(id rep) {
    NSArray *views = nil;
    @try { views = [rep valueForKey:@"_backingViews"]; } @catch (__unused NSException *e) { return; }
    for (NSView *v in views) {
        if (![v isKindOfClass:NSView.class] || NSHeight(v.bounds) < 1) continue;
        CGFloat scale = v.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 2;
        id img = mb_bar(NSHeight(v.bounds), scale);
        if (v.layer.contents == img) continue;
        v.layer.contents = img;
        v.layer.contentsGravity = kCAGravityResize;          // 1 px wide: stretched across only
        v.layer.contentsScale = scale;
    }
}

__attribute__((constructor)) static void tpsmenubar_load(void) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 15) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        static IMP rootOrig;
        BOOL root = mb_hook(NSClassFromString(@"NSMenuBarRepresentation"), NSSelectorFromString(@"_rootBackingView"), "@16@0:8", ^id(id me) {
            id r = ((id (*)(id, SEL))rootOrig)(me, NSSelectorFromString(@"_rootBackingView"));
            mb_paint(me);
            return r;
        }, &rootOrig);
        Class pres = NSClassFromString(@"NSMenuBarPresentationInstance");
        BOOL opaque = pres && mb_hook(object_getClass(pres), NSSelectorFromString(@"_isMenuBarTransparencyEnabled"), "B16@0:8", ^BOOL(id me) { return NO; }, NULL);
        BOOL titles = mb_hook(NSClassFromString(@"NSMenuBarItemView"), @selector(appearance), "@16@0:8", ^id(id me) { return [NSAppearance appearanceNamed:NSAppearanceNameAqua]; }, NULL);
        // SL's Lucida Grande (14 pt on its 22-pt bar, bold for the app's name), scaled with the bar
        static IMP fontOrig;
        BOOL font = mb_hook(NSClassFromString(@"NSMenuBarItemView"), NSSelectorFromString(@"_effectiveFont"), "@16@0:8", ^id(id me) {
            NSFont *f = ((id (*)(id, SEL))fontOrig)(me, NSSelectorFromString(@"_effectiveFont"));
            BOOL bold = (f.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0;
            return [NSFont fontWithName:bold ? @"LucidaGrande-Bold" : @"LucidaGrande" size:round(14 * mb_k(mb_H()) * 2) / 2] ?: f;
        }, &fontOrig);
        // SL's Apple (SArtFile), scaled with the bar
        static IMP imageOrig;
        BOOL apple = mb_hook(NSMenuItem.class, @selector(image), "@16@0:8", ^id(NSMenuItem *me) {
            id img = ((id (*)(id, SEL))imageOrig)(me, @selector(image));
            SEL is = NSSelectorFromString(@"_isAppleMenuItem");
            if (![me respondsToSelector:is] || !((BOOL (*)(id, SEL))objc_msgSend)(me, is)) return img;
            NSImage *sl = mb_art(@"menubar-apple");
            if (!sl) return img;
            NSImage *out = [sl copy]; CGFloat k = mb_k(mb_H());
            out.size = NSMakeSize(round(19 * k), round(22 * k));
            return out;
        }, &imageOrig);
        mb_log([NSString stringWithFormat:@"install: bar %d opaque %d titles %d font %d apple %d", root, opaque, titles, font, apple]);
        SEL is = NSSelectorFromString(@"_menuBarImpl"), es = NSSelectorFromString(@"forEachRepresentationViewDo:");
        id impl = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;
        if ([impl respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(impl, es, ^(id r) { mb_paint(r); });
        SEL uf = NSSelectorFromString(@"updateFontInAllMenuBars");                // titles were laid out before the font hook
        if ([impl respondsToSelector:uf]) ((void (*)(id, SEL))objc_msgSend)(impl, uf);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{   // one-shot: what the bar holds
            if ([impl respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(impl, es, ^(id r) {
                NSArray *views = nil; @try { views = [r valueForKey:@"_backingViews"]; } @catch (__unused NSException *e) {}
                for (NSView *v in views) {
                    NSMutableString *out = [NSMutableString stringWithFormat:@"backing %s %@", object_getClassName(v), NSStringFromRect(v.frame)];
                    NSMutableArray *q = [NSMutableArray arrayWithObject:@[v, @0]]; int n = 0;
                    while (q.count && n++ < 40) { NSArray *e = q.firstObject; [q removeObjectAtIndex:0]; NSView *x = e[0]; int d = [e[1] intValue];
                        NSString *extra = [x isKindOfClass:NSTextField.class] ? [NSString stringWithFormat:@" '%@' %@", ((NSTextField *)x).stringValue, ((NSTextField *)x).font.fontName]
                                        : [x isKindOfClass:NSImageView.class] ? [NSString stringWithFormat:@" image %@", NSStringFromSize(((NSImageView *)x).image.size)] : @"";
                        [out appendFormat:@" | %d %s %@%@", d, object_getClassName(x), NSStringFromRect(x.frame), extra];
                        NSInteger i = 0; for (NSView *c in x.subviews) [q insertObject:@[c, @(d + 1)] atIndex:i++]; }
                    mb_log(out);
                }
            });
        });
    });
}
