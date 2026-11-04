// TenPointSix menu bar (separate dylib for now): SL's opaque bar. The bar's backing layers live in each app
// (-[NSMenuBarRepresentation _rootBackingView], schm1dt's route), so no WindowServer injection is needed.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>

static void mb_log(NSString *s) { NSLog(@"tpsmenubar %@", s); }      // the unified log: sandboxed apps can't write /tmp

// SL VM: a 22-pt bar, rows 0-11 white, 12-20 fading 251 → 214, row 21 the 76 line under it; drawn at 2x
static id mb_bar(void) {
    static CGImageRef img;
    if (!img) {
        static const uint8_t rows[22] = {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 251, 246, 242, 238, 233, 229, 224, 219, 214, 76};
        uint8_t px[2 * 44 * 4];
        for (int y = 0; y < 44; y++) for (int x = 0; x < 2; x++) { uint8_t *p = px + (y * 2 + x) * 4; p[0] = p[1] = p[2] = rows[y / 2]; p[3] = 255; }
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(px, 2, 44, 8, 8, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        img = CGBitmapContextCreateImage(c);
        CGContextRelease(c); CGColorSpaceRelease(cs);
    }
    return (__bridge id)img;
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
    for (NSView *v in views) if ([v isKindOfClass:NSView.class] && v.layer.contents != mb_bar()) {
        v.layer.contents = mb_bar();
        v.layer.contentsGravity = kCAGravityResize;
        v.layer.contentsScale = 2;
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
        mb_log([NSString stringWithFormat:@"install: bar %d opaque %d titles %d", root, opaque, titles]);
        SEL is = NSSelectorFromString(@"_menuBarImpl"), es = NSSelectorFromString(@"forEachRepresentationViewDo:");
        id impl = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;
        if ([impl respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(impl, es, ^(id r) { mb_paint(r); });
    });
}
