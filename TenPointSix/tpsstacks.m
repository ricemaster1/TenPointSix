#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "ZKSwizzle.h"

static void st_log(NSString *s) { NSLog(@"tpsstacks %@", s); }

static NSColor *st_bg(void)    { return [NSColor colorWithSRGBRed:60/255.0 green:60/255.0 blue:62/255.0 alpha:0.94]; }
static NSColor *st_hover(void) { return [NSColor colorWithSRGBRed:67/255.0 green:68/255.0 blue:70/255.0 alpha:0.85]; }
static NSColor *st_edge(void)  { return [NSColor colorWithSRGBRed:59/255.0 green:60/255.0 blue:62/255.0 alpha:1.0]; }
static const CGFloat st_corner = 10;

static CALayer *st_flatBackdrop(CGFloat radius) {
    CALayer *l = [CALayer layer];
    l.backgroundColor = st_bg().CGColor;
    l.cornerRadius = radius > 0 ? radius : st_corner;
    l.borderColor = st_edge().CGColor;
    l.borderWidth = 1;
    l.opacity = 0.97;
    l.masksToBounds = YES;
    return l;
}

#pragma mark - ECRoundBackdropLayerController: substitute the flat dark backdrop for the material one

@interface TPS_RoundBackdropController : NSObject @end
@implementation TPS_RoundBackdropController
- (id)_makeBackdropLayer {
    id orig = ZKOrig(id);
    CGFloat radius = st_corner;
    @try {
        if ([self respondsToSelector:NSSelectorFromString(@"radius")])
            radius = ((CGFloat (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"radius"));
    } @catch (__unused NSException *e) {}
    CALayer *flat = st_flatBackdrop(radius);
    @try { if ([orig isKindOfClass:CALayer.class]) flat.frame = ((CALayer *)orig).frame; } @catch (__unused NSException *e) {}
    return flat;
}
@end

#pragma mark - ECMaterialLayer: strip the vibrant material, force SL's flat dark

@interface TPS_MaterialLayer : CALayer @end
@implementation TPS_MaterialLayer
- (void)setVibrantCompositingFilter:(NSString *)f { ZKOrig(void, (NSString *)nil); }
- (void)setCompositingFilter:(id)f { ZKOrig(void, (id)nil); }
- (void)setBackgroundFilters:(NSArray *)f { ZKOrig(void, (NSArray *)nil); }
- (void)setBackgroundColor:(CGColorRef)c { ZKOrig(void, st_bg().CGColor); }
- (void)setOpacity:(float)o { ZKOrig(void, (float)0.94); }
@end

#pragma mark - _DOCKStackGridHoverLayer: the lighter rounded-square hover

@interface TPS_StackGridHoverLayer : CALayer @end
@implementation TPS_StackGridHoverLayer
- (void)setBackgroundColor:(CGColorRef)c { ZKOrig(void, st_hover().CGColor); }
- (void)setCornerRadius:(CGFloat)r { ZKOrig(void, 8.0); }
- (void)setOpacity:(float)o { ZKOrig(void, (float)0.85); }
@end

#pragma mark - BezelIconListLabelLayer: white filename label

@interface TPS_StackLabelLayer : CALayer @end
@implementation TPS_StackLabelLayer
- (void)setForegroundColor:(CGColorRef)c { ZKOrig(void, NSColor.whiteColor.CGColor); }
@end

#pragma mark - DOCKStackGoBackButtonLayer: light-on-dark button

@interface TPS_StackGoBackLayer : CALayer @end
@implementation TPS_StackGoBackLayer
- (void)setBackgroundColor:(CGColorRef)c { ZKOrig(void, st_hover().CGColor); }
- (void)setCornerRadius:(CGFloat)r { ZKOrig(void, 6.0); }
@end

#pragma mark - ECRoundBackdropLayerController: force the dark material style

@interface TPS_RoundBackdropStyle : NSObject @end
@implementation TPS_RoundBackdropStyle
- (void)setMaterialStyle:(NSInteger)style { ZKOrig(void, (NSInteger)2); }
- (void)setAppearance:(NSInteger)a { ZKOrig(void, (NSInteger)2); }
@end

#pragma mark - install

static BOOL st_hook(void) {
    BOOL ok = NO;
    if (objc_getClass("ECRoundBackdropLayerController")) { ZKSwizzle(TPS_RoundBackdropController, ECRoundBackdropLayerController); ZKSwizzle(TPS_RoundBackdropStyle, ECRoundBackdropLayerController); ok = YES; }
    if (objc_getClass("ECMaterialLayer")) { ZKSwizzle(TPS_MaterialLayer, ECMaterialLayer); ok = YES; }
    if (objc_getClass("_DOCKStackGridHoverLayer")) { ZKSwizzle(TPS_StackGridHoverLayer, _DOCKStackGridHoverLayer); ok = YES; }
    if (objc_getClass("BezelIconListLabelLayer")) { ZKSwizzle(TPS_StackLabelLayer, BezelIconListLabelLayer); ok = YES; }
    if (objc_getClass("DOCKStackGoBackButtonLayer")) { ZKSwizzle(TPS_StackGoBackLayer, DOCKStackGoBackButtonLayer); ok = YES; }
    return ok;
}

void stacks_install(void) {
    st_log(@"install: gating for com.apple.dock, deferring hook until stack classes load");
    __block int tries = 0;
    void (^attempt)(void) = ^{
        tries++;
        if (st_hook()) { st_log([NSString stringWithFormat:@"installed (backdrop + stack layers hooked) on try %d", tries]); return; }
        if (tries < 40) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), attempt);
        else st_log([NSString stringWithFormat:@"gave up: no stack classes after %d tries", tries]);
    };
    dispatch_async(dispatch_get_main_queue(), attempt);
}
