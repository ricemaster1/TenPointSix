#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import "ZKSwizzle.h"

@interface NSObject (TPSIcnsIcon) - (instancetype)initWithContentOfURL:(NSURL *)url; @end

static NSDictionary *di_ext, *di_uti, *di_app;
static NSString *di_dir;
static NSMutableDictionary *di_icons;
static os_unfair_lock di_lock = OS_UNFAIR_LOCK_INIT;
static int di_logged;

static NSString *di_bundle_id(NSURL *url) {
    static NSMutableDictionary *ids; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    if (![url.pathExtension isEqualToString:@"app"]) return nil;
    os_unfair_lock_lock(&lock); if (!ids) ids = [NSMutableDictionary new]; NSString *b = ids[url.path]; os_unfair_lock_unlock(&lock);
    if (b) return b.length ? b : nil;
    b = [NSBundle bundleWithURL:url].bundleIdentifier ?: @"";
    os_unfair_lock_lock(&lock); ids[url.path] = b; os_unfair_lock_unlock(&lock);
    return b.length ? b : nil;
}
static id di_icns(NSString *file, NSString *kind, NSString *key) {
    os_unfair_lock_lock(&di_lock);
    id sl = di_icons[file];
    if (!sl) {
        NSString *p = [di_dir stringByAppendingPathComponent:file];
        if ([NSFileManager.defaultManager isReadableFileAtPath:p]) sl = [[objc_getClass("ISIcnsIcon") alloc] initWithContentOfURL:[NSURL fileURLWithPath:p]];
        if (sl) di_icons[file] = sl;
        if (di_logged < 16) { di_logged++; NSLog(@"tpsdocicons: %@ %@ → %@%@", kind, key, file, sl ? @"" : @" unreadable"); }
    }
    os_unfair_lock_unlock(&di_lock);
    return sl;
}
static id di_sl(id icon) {
    static Class tagC, typeC, folderC, bundleC, bidC, identC;
    if (!tagC) { tagC = objc_getClass("ISTagIcon"); typeC = objc_getClass("ISTypeIcon"); folderC = objc_getClass("ISGenericFolderIcon"); bundleC = objc_getClass("ISBundleIcon"); bidC = objc_getClass("ISBundleIdentifierIcon"); identC = objc_getClass("ISApplicationIdentityIcon"); }
    Class c = object_getClass(icon);
    NSString *file = nil, *key = nil;
    if (c == tagC) {
        NSString *cls = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tagClass"));
        if (![cls isEqual:@"public.filename-extension"]) return nil;
        key = [((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tag")) lowercaseString];
        NSString *base = [icon respondsToSelector:sel_registerName("baseType")] ? ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("baseType")) : nil;
        if ([base isEqual:@"public.folder"] || [key isEqual:@"localized"]) key = @"public.folder";
        file = key ? ([key isEqual:@"public.folder"] ? di_uti[key] : di_ext[key]) : nil;
    } else if (c == typeC || (folderC && c == folderC && [icon respondsToSelector:sel_registerName("type")])) {
        key = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("type"));
        file = key ? di_uti[key] : nil;
    } else if (c == bundleC) {
        key = di_bundle_id(((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("url")));
        file = key ? di_app[key] : nil;
    } else if (c == bidC || c == identC) {
        key = ((id (*)(id, SEL))objc_msgSend)(icon, c == bidC ? sel_registerName("bundleIdentifier") : sel_registerName("identityString"));
        file = key ? di_app[key] : nil;
    }
    return file ? di_icns(file, c == tagC ? @"tag" : (c == typeC || c == folderC) ? @"type" : @"app", key) : nil;
}

static id di_image(id sl, id d) {
    ((void (*)(id, SEL, id))objc_msgSend)(sl, sel_registerName("prepareImagesForImageDescriptors:"), @[d]);
    return ((id (*)(id, SEL, id))objc_msgSend)(sl, sel_registerName("imageForImageDescriptor:"), d);
}

@interface TPS_DocIcon : NSObject @end
@implementation TPS_DocIcon
- (id)imageForImageDescriptor:(id)d { id sl = d ? di_sl(self) : nil; return sl ? di_image(sl, d) : ZKOrig(id, d); }
- (id)imageForDescriptor:(id)d { id sl = d ? di_sl(self) : nil; return sl ? di_image(sl, d) : ZKOrig(id, d); }
- (void)getImageForImageDescriptor:(id)d completion:(void (^)(id))done {
    id sl = d && done ? di_sl(self) : nil;
    if (sl) { done(di_image(sl, d)); return; }
    ZKOrig(void, d, done);
}
- (CGImageRef)CGImageForImageDescriptor:(id)d {
    id sl = d ? di_sl(self) : nil;
    if (!sl) return ZKOrig(CGImageRef, d);
    ((void (*)(id, SEL, id))objc_msgSend)(sl, sel_registerName("prepareImagesForImageDescriptors:"), @[d]);
    return ((CGImageRef (*)(id, SEL, id))objc_msgSend)(sl, sel_registerName("CGImageForImageDescriptor:"), d);
}
- (void)getCGImageForImageDescriptor:(id)d completion:(void (^)(CGImageRef))done {
    id sl = d && done ? di_sl(self) : nil;
    if (!sl) { ZKOrig(void, d, done); return; }
    ((void (*)(id, SEL, id))objc_msgSend)(sl, sel_registerName("prepareImagesForImageDescriptors:"), @[d]);
    done(((CGImageRef (*)(id, SEL, id))objc_msgSend)(sl, sel_registerName("CGImageForImageDescriptor:"), d));
}
- (id)imageForSize:(CGSize)size scale:(double)scale {
    id sl = di_sl(self);
    return sl ? ((id (*)(id, SEL, CGSize, double))objc_msgSend)(sl, sel_registerName("imageForSize:scale:"), size, scale) : ZKOrig(id, size, scale);
}
@end
@interface TPS_DocIconFactory : NSObject @end
@implementation TPS_DocIconFactory
+ (id)_iconForURL:(NSURL *)u {
    NSString *bid = di_bundle_id(u), *file = bid ? di_app[bid] : nil;
    return (file ? di_icns(file, @"app", bid) : nil) ?: ZKOrig(id, u);
}
+ (id)_iconForURL:(NSURL *)u options:(unsigned long long)o {
    NSString *bid = di_bundle_id(u), *file = bid ? di_app[bid] : nil;
    return (file ? di_icns(file, @"app", bid) : nil) ?: ZKOrig(id, u, o);
}
@end

void docicons_install(void) {
    const char *art = getenv("TPS_ART");
    di_dir = art ? @(art) : @"/private/var/ammonia/core/tweaks/TenPointSix.bundle/Contents/Resources";
    NSDictionary *map = [NSDictionary dictionaryWithContentsOfFile:[di_dir stringByAppendingPathComponent:@"docicons.plist"]];
    if (!map || !objc_getClass("ISConcreteIcon") || !objc_getClass("ISIcnsIcon")) { NSLog(@"tpsdocicons: no map or IconServices, not hooking"); return; }
    di_ext = map[@"ext"]; di_uti = map[@"uti"]; di_app = map[@"app"] ?: @{};
    di_icons = [NSMutableDictionary new];
    @try { ZKSwizzle(TPS_DocIcon, ISConcreteIcon); ZKSwizzle(TPS_DocIconFactory, ISIconFactory); }
    @catch (NSException *e) { NSLog(@"tpsdocicons: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsdocicons: hooked (%lu extensions, %lu UTIs, %lu apps)", (unsigned long)di_ext.count, (unsigned long)di_uti.count, (unsigned long)di_app.count);
}

static CGImageRef dt_generic_art(size_t w, size_t h) {
    static NSMutableDictionary *cache; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    NSString *key = [NSString stringWithFormat:@"%zux%zu", w, h];
    os_unfair_lock_lock(&lock); if (!cache) cache = [NSMutableDictionary new]; id hit = cache[key]; os_unfair_lock_unlock(&lock);
    if (hit) return (__bridge CGImageRef)hit;
    size_t side = MIN(w, h), src = side <= 16 ? 16 : side <= 32 ? 32 : side <= 128 ? 128 : 512;
    NSURL *u = [NSURL fileURLWithPath:[di_dir stringByAppendingPathComponent:[NSString stringWithFormat:@"ql-generic-artwork-%zu.png", src]]];
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
    CGImageRef tile = s ? CGImageSourceCreateImageAtIndex(s, 0, NULL) : NULL;
    if (s) CFRelease(s);
    if (!tile || !side) { if (tile) CGImageRelease(tile); return NULL; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGFloat t = round(side * (CGFloat)CGImageGetWidth(tile) / src);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake(round((w - t) / 2), round((h - t) / 2), t, t), tile);
    CGImageRef img = c ? CGBitmapContextCreateImage(c) : NULL;
    if (c) CGContextRelease(c);
    CGImageRelease(tile);
    if (!img) return NULL;
    os_unfair_lock_lock(&lock); cache[key] = (__bridge_transfer id)img; os_unfair_lock_unlock(&lock);
    return img;
}
static BOOL dt_has_artwork(NSURL *u) {
    static Class asset; static dispatch_once_t once;
    dispatch_once(&once, ^{ dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY); asset = objc_getClass("AVURLAsset"); });
    if (!asset || !u.isFileURL) return NO;
    SEL mk = sel_registerName("URLAssetWithURL:options:"), cm = sel_registerName("commonMetadata"), ck = sel_registerName("commonKey");
    id a = ((id (*)(id, SEL, id, id))objc_msgSend)(asset, mk, u, nil);
    NSArray *items = [a respondsToSelector:cm] ? ((id (*)(id, SEL))objc_msgSend)(a, cm) : nil;
    for (id it in items) if ([it respondsToSelector:ck] && [((id (*)(id, SEL))objc_msgSend)(it, ck) isEqual:@"artwork"]) return YES;
    return NO;
}
static id dt_rep(id request) {
    SEL ss = sel_registerName("size"), sc = sel_registerName("scale");
    SEL init = sel_registerName("initWithThumbnailType:iconFlavor:CGImage:scale:contentRect:generatedProperties:");
    Class R = objc_getClass("QLThumbnailRepresentation"), M = objc_getClass("QLThumbnailMetadata");
    if (![R instancesRespondToSelector:init] || ![request respondsToSelector:ss] || ![request respondsToSelector:sc]) return nil;
    CGSize pt = ((CGSize (*)(id, SEL))objc_msgSend)(request, ss);
    CGFloat k = ((CGFloat (*)(id, SEL))objc_msgSend)(request, sc); if (k <= 0) k = 1;
    CGImageRef img = dt_generic_art((size_t)ceil(pt.width * k), (size_t)ceil(pt.height * k));
    if (!img) return nil;
    CGRect r = CGRectMake(0, 0, CGImageGetWidth(img) / k, CGImageGetHeight(img) / k);
    return ((id (*)(id, SEL, NSInteger, int, CGImageRef, double, CGRect, id))objc_msgSend)([R alloc], init, 2, 0, img, k, r, M ? [M new] : nil);
}

@interface TPS_DocThumbs : NSObject @end
@implementation TPS_DocThumbs
- (void)generateBestRepresentationForRequest:(id)request completionHandler:(void (^)(id, NSError *))done {
    static id audio; static dispatch_once_t once;
    dispatch_once(&once, ^{ audio = ((id (*)(id, SEL, id))objc_msgSend)(objc_getClass("UTType"), sel_registerName("typeWithIdentifier:"), @"public.audio"); });
    SEL ct = sel_registerName("contentType"), conf = sel_registerName("conformsToType:"), fu = sel_registerName("fileURL");
    id type = done && audio && [request respondsToSelector:ct] ? ((id (*)(id, SEL))objc_msgSend)(request, ct) : nil;
    if (![type respondsToSelector:conf] || !((BOOL (*)(id, SEL, id))objc_msgSend)(type, conf, audio)) { ZKOrig(void, request, done); return; }
    ZKIMP orig = ZKOriginalImplementation(self, _cmd, __PRETTY_FUNCTION__);
    SEL sel = _cmd;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSURL *u = [request respondsToSelector:fu] ? ((id (*)(id, SEL))objc_msgSend)(request, fu) : nil;
        BOOL art = NO;
        @try { art = dt_has_artwork(u); } @catch (NSException *e) { art = NO; }
        id rep = art ? nil : dt_rep(request);
        if (rep) done(rep, nil);
        else ((void (*)(id, SEL, id, id))orig)(self, sel, request, done);
    });
}
@end

void docthumbs_install(void) {
    if (!di_ext) return;
    dlopen("/System/Library/Frameworks/QuickLookThumbnailing.framework/QuickLookThumbnailing", RTLD_LAZY);
    Class g = objc_getClass("QLThumbnailGenerator");
    Method m = g ? class_getInstanceMethod(g, sel_registerName("generateBestRepresentationForRequest:completionHandler:")) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), "v32@0:8@16@?24") || !objc_getClass("UTType") || !objc_getClass("QLThumbnailRepresentation")) {
        NSLog(@"tpsdocicons: no thumbnail hook point, audio previews stay Sequoia's"); return; }
    @try { NSLog(@"tpsdocicons: audio previews %@", ZKSwizzle(TPS_DocThumbs, QLThumbnailGenerator) ? @"hooked" : @"FAILED"); }
    @catch (NSException *x) { NSLog(@"tpsdocicons: thumbnail hook threw %@: %@", x.name, x.reason); }
}
