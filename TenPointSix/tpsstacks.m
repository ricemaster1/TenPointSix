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

#pragma mark - ECMaterialLayer: render SL's flat dark instead of the vibrant material blur

@interface TPS_MaterialLayer : CALayer @end
@implementation TPS_MaterialLayer
- (void)drawInContext:(CGContextRef)ctx {
    CGContextSaveGState(ctx);
    CGPathRef path = self.cornerRadius > 0
        ? CGPathCreateWithRoundedRect(self.bounds, self.cornerRadius, self.cornerRadius, NULL)
        : CGPathCreateWithRect(self.bounds, NULL);
    CGContextAddPath(ctx, path);
    CGContextClip(ctx);
    CGContextSetFillColorWithColor(ctx, st_bg().CGColor);
    CGContextFillRect(ctx, self.bounds);
    CGContextRestoreGState(ctx);
    if (path) CGPathRelease(path);
}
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

#pragma mark - install

void stacks_install(void) {
    BOOL ok = NO;
    if (objc_getClass("ECRoundBackdropLayerController")) { ZKSwizzle(TPS_RoundBackdropController, ECRoundBackdropLayerController); ok = YES; }
    if (objc_getClass("ECMaterialLayer")) { ZKSwizzle(TPS_MaterialLayer, ECMaterialLayer); ok = YES; }
    if (objc_getClass("_DOCKStackGridHoverLayer")) { ZKSwizzle(TPS_StackGridHoverLayer, _DOCKStackGridHoverLayer); ok = YES; }
    if (objc_getClass("BezelIconListLabelLayer")) { ZKSwizzle(TPS_StackLabelLayer, BezelIconListLabelLayer); ok = YES; }
    if (objc_getClass("DOCKStackGoBackButtonLayer")) { ZKSwizzle(TPS_StackGoBackLayer, DOCKStackGoBackButtonLayer); ok = YES; }
    st_log(ok ? @"installed (backdrop + stack layers hooked)" : @"no stack classes found");
}
