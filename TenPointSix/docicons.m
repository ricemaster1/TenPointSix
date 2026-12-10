#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import "ZKSwizzle.h"

@interface NSObject (TPSIcnsIcon) - (instancetype)initWithContentOfURL:(NSURL *)url; - (instancetype)initWithIcnsData:(NSData *)data; @end
BOOL tps_skip(const char *module);                                                       // TenPointSix.m: /tmp/tenpointsix.skip

static NSDictionary *di_ext, *di_uti, *di_app, *di_badge, *di_vol;
static NSString *di_dir;
static NSMutableDictionary *di_icons;
static os_unfair_lock di_lock = OS_UNFAIR_LOCK_INIT;
static int di_logged;

static NSString *di_bundle_id(NSURL *url) {                                             // the bundle id behind an app's URL, remembered per path
    static NSMutableDictionary *ids; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    if (![url.pathExtension isEqualToString:@"app"]) return nil;
    os_unfair_lock_lock(&lock); if (!ids) ids = [NSMutableDictionary new]; NSString *b = ids[url.path]; os_unfair_lock_unlock(&lock);
    if (b) return b.length ? b : nil;
    b = [NSBundle bundleWithURL:url].bundleIdentifier ?: @"";
    os_unfair_lock_lock(&lock); ids[url.path] = b; os_unfair_lock_unlock(&lock);
    return b.length ? b : nil;
}
static NSData *di_badged(NSString *file, NSArray *badges) {                             // SL's composite icon: each badge's full-canvas art over every rep of the icon, one icns
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:[di_dir stringByAppendingPathComponent:file]], NULL);
    size_t n = s ? CGImageSourceGetCount(s) : 0;
    NSMutableArray *bs = [NSMutableArray new];
    for (NSString *b in badges) {
        CGImageSourceRef bsrc = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:[di_dir stringByAppendingPathComponent:b]], NULL);
        if (!bsrc || !CGImageSourceGetCount(bsrc)) { if (bsrc) CFRelease(bsrc); n = 0; break; }
        [bs addObject:CFBridgingRelease(bsrc)];
    }
    NSMutableDictionary *last = [NSMutableDictionary new];                              // one rep per size + DPI, the deepest (last): old icns carry 1-bit/4-bit duplicates first
    for (size_t i = 0; i < n; i++) {
        NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(s, i, NULL));
        last[@([p[(id)kCGImagePropertyPixelWidth] unsignedLongValue] * 10000 + [p[(id)kCGImagePropertyDPIWidth] unsignedLongValue])] = @(i);
    }
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef d = last.count ? CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("com.apple.icns"), last.count, NULL) : NULL;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    for (size_t i = 0; d && i < n; i++) {
        if (![last.allValues containsObject:@(i)]) continue;
        CGImageRef img = CGImageSourceCreateImageAtIndex(s, i, NULL);
        if (!img) continue;
        size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
        CGColorSpaceRef cs = CGImageGetColorSpace(img);                                    // the icon's own space: its pixels pass through untouched
        CGContextRef c = cs && CGColorSpaceGetModel(cs) == kCGColorSpaceModelRGB ? CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast) : NULL;
        if (!c) c = CGBitmapContextCreate(NULL, w, h, 8, 0, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
        for (id b in bs) {                                                                 // the badge's rep this size, else the next size up, else its largest
            CGImageSourceRef bsrc = (__bridge CGImageSourceRef)b;
            size_t best = 0, bw = 0;
            for (size_t j = 0; j < CGImageSourceGetCount(bsrc); j++) {
                NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(bsrc, j, NULL));
                size_t pw = [p[(id)kCGImagePropertyPixelWidth] unsignedLongValue];
                if (!bw || (pw >= w && (bw < w || pw < bw)) || (bw < w && pw > bw)) { best = j; bw = pw; }
            }
            CGImageRef bi = CGImageSourceCreateImageAtIndex(bsrc, best, NULL);
            if (bi) { CGContextDrawImage(c, CGRectMake(0, 0, w, h), bi); CGImageRelease(bi); }
        }
        CGImageRef o = CGBitmapContextCreateImage(c);
        CGContextRelease(c);
        CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(s, i, NULL);             // DPI: an @2x rep keeps its slot
        if (o) CGImageDestinationAddImage(d, o, props);
        if (props) CFRelease(props);
        if (o) CGImageRelease(o);
        CGImageRelease(img);
    }
    CGColorSpaceRelease(srgb);
    BOOL ok = d && CGImageDestinationFinalize(d);
    if (d) CFRelease(d);
    if (s) CFRelease(s);
    return ok ? out : nil;
}
static id di_icns(NSString *file, NSArray *badges, NSString *kind, NSString *key) {     // SL's .icns as an ISIcnsIcon, one per file (+ badges)
    NSString *k = badges.count ? [[@[file] arrayByAddingObjectsFromArray:badges] componentsJoinedByString:@"+"] : file;
    os_unfair_lock_lock(&di_lock);
    id sl = di_icons[k];
    os_unfair_lock_unlock(&di_lock);
    if (sl) return sl;
    NSString *p = [di_dir stringByAppendingPathComponent:file];                         // unreadable (mid-deploy, a bad plist entry): Sequoia's icon this time, retried next time
    if (badges.count) { NSData *data = di_badged(file, badges); if (data) sl = [[objc_getClass("ISIcnsIcon") alloc] initWithIcnsData:data]; }   // built outside the lock: two threads may both build, the first insert wins
    else if ([NSFileManager.defaultManager isReadableFileAtPath:p]) sl = [[objc_getClass("ISIcnsIcon") alloc] initWithContentOfURL:[NSURL fileURLWithPath:p]];
    os_unfair_lock_lock(&di_lock);
    id have = di_icons[k];
    if (have) sl = have; else if (sl) di_icons[k] = sl;
    if (!have && di_logged < 16) { di_logged++; NSLog(@"tpsdocicons: %@ %@ → %@%@", kind, key, k, sl ? @"" : @" unreadable"); }
    os_unfair_lock_unlock(&di_lock);
    return sl;
}
static id di_volume_of(id icon) {                                                       // a volume whose own icon won't load (/'s dangling .VolumeIcon.icns): its ISVolumeIcon, IconServices' fallback
    static char k;
    id v = objc_getAssociatedObject(icon, &k);
    if (!v) {
        NSURL *u = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("url"));
        NSNumber *vol = nil;
        [u getResourceValue:&vol forKey:NSURLIsVolumeKey error:NULL];
        Class icns = objc_getClass("ISIcns"); SEL load = sel_registerName("icnsWithContentsOfURL:");
        if (vol.boolValue && [icns respondsToSelector:load] && !((id (*)(id, SEL, id))objc_msgSend)(icns, load, u))   // no ISIcns: can't tell, the user's
            v = ((id (*)(id, SEL, id))objc_msgSend)(objc_getClass("ISVolumeIcon"), sel_registerName("concreteIconForVolumeURL:"), u);
        objc_setAssociatedObject(icon, &k, v ?: NSNull.null, OBJC_ASSOCIATION_RETAIN);
    }
    return v == NSNull.null ? nil : v;
}
static id di_sl(id icon) {
    static Class tagC, typeC, folderC, bundleC, bidC, identC, decoC, aliasC, volC, customC, deviceC;
    if (!tagC) { tagC = objc_getClass("ISTagIcon"); typeC = objc_getClass("ISTypeIcon"); folderC = objc_getClass("ISGenericFolderIcon"); bundleC = objc_getClass("ISBundleIcon"); bidC = objc_getClass("ISBundleIdentifierIcon"); identC = objc_getClass("ISApplicationIdentityIcon"); decoC = objc_getClass("ISDecoratedIcon"); aliasC = objc_getClass("ISAliasIcon"); volC = objc_getClass("ISVolumeIcon"); customC = objc_getClass("ISCustomIcon"); deviceC = objc_getClass("ISCurrentDeviceIcon"); }
    NSMutableArray *badges = nil;                                                        // a locked / aliased / private item: its icon under IconServices' decorations, innermost first
    Class c = object_getClass(icon);
    for (int depth = 0; depth < 4 && icon && (c == decoC || c == aliasC); depth++, c = object_getClass(icon)) {
        NSMutableArray *level = [NSMutableArray new];
        for (id d in ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("decorations"))) {
            NSString *f = [d respondsToSelector:sel_registerName("identifier")] ? di_badge[((id (*)(id, SEL))objc_msgSend)(d, sel_registerName("identifier"))] : nil;
            if (!f) return nil;                                                          // a decoration SL had no badge for: Sequoia's whole icon
            [level addObject:f];
        }
        if (!badges) badges = [NSMutableArray new];
        [badges replaceObjectsInRange:NSMakeRange(0, 0) withObjectsFromArray:level];
        if (c == aliasC && !((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("resolvedIcon"))) ((void (*)(id, SEL))objc_msgSend)(icon, sel_registerName("resolve"));   // as its makeResourceProvider does
        icon = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("icon"));            // ISAliasIcon: the target's icon once resolved
    }
    NSString *file = nil, *key = nil;
    if (c == customC) { if (!(icon = di_volume_of(icon))) return nil; c = object_getClass(icon); }   // a real custom icon stays the user's
    if (c == volC) {                                                                     // the IOMedia's kext icon, else (a server) its type code
        NSString *kext = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("kextBundleIdentifier")), *name = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("kextIconName"));
        key = kext && name ? [NSString stringWithFormat:@"%@/%@", kext, name] : NSFileTypeForHFSTypeCode(((unsigned (*)(id, SEL))objc_msgSend)(icon, sel_registerName("typeCode")));
        return di_vol[key] ? di_icns(di_vol[key], badges, @"volume", key) : nil;
    }
    if (c == deviceC) return di_vol[@"device"] ? di_icns(di_vol[@"device"], badges, @"volume", @"device") : nil;   // this Mac: SL's MacBook Pro, as the sidebar
    if (c == tagC) {
        NSString *cls = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tagClass"));
        if ([cls isEqual:@"com.apple.ostype"]) {                                         // NSWorkspace's symlink icon: 'fldr'
            id t = ((id (*)(id, SEL, id, id, id))objc_msgSend)(objc_getClass("UTType"), sel_registerName("typeWithTag:tagClass:conformingToType:"), ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tag")), cls, nil);
            key = ((id (*)(id, SEL))objc_msgSend)(t, sel_registerName("identifier"));
            file = key ? di_uti[key] : nil;
            return file ? di_icns(file, badges, @"ostype", key) : nil;
        }
        if (![cls isEqual:@"public.filename-extension"]) return nil;
        key = [((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tag")) lowercaseString];
        NSString *base = [icon respondsToSelector:sel_registerName("baseType")] ? ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("baseType")) : nil;
        if ([base isEqual:@"public.folder"] || [key isEqual:@"localized"]) key = @"public.folder";   // a folder whose name has an extension (Media.localized)
        file = key ? ([key isEqual:@"public.folder"] ? di_uti[key] : di_ext[key]) : nil;
    } else if (c == typeC || (folderC && c == folderC && [icon respondsToSelector:sel_registerName("type")])) {         // ISGenericFolderIcon = a plain folder
        key = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("type"));
        file = key ? di_uti[key] : nil;
    } else if (c == bundleC) {
        key = di_bundle_id(((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("url")));
        file = key ? di_app[key] : nil;
    } else if (c == bidC || c == identC) {
        key = ((id (*)(id, SEL))objc_msgSend)(icon, c == bidC ? sel_registerName("bundleIdentifier") : sel_registerName("identityString"));
        file = key ? di_app[key] : nil;
    }
    return file ? di_icns(file, badges, c == tagC ? @"tag" : (c == typeC || c == folderC) ? @"type" : @"app", key) : nil;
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
@implementation TPS_DocIconFactory                                                        // an application's icon object itself, whichever way it is then drawn
+ (id)_iconForURL:(NSURL *)u {
    NSString *bid = di_bundle_id(u), *file = bid ? di_app[bid] : nil;
    return (file ? di_icns(file, nil, @"app", bid) : nil) ?: ZKOrig(id, u);
}
+ (id)_iconForURL:(NSURL *)u options:(unsigned long long)o {
    NSString *bid = di_bundle_id(u), *file = bid ? di_app[bid] : nil;
    return (file ? di_icns(file, nil, @"app", bid) : nil) ?: ZKOrig(id, u, o);
}
@end

void docicons_install(void) {
    const char *art = getenv("TPS_ART");   // harness only
    di_dir = art ? @(art) : @"/private/var/ammonia/core/tweaks/TenPointSix.bundle/Contents/Resources";
    NSDictionary *map = [NSDictionary dictionaryWithContentsOfFile:[di_dir stringByAppendingPathComponent:@"docicons.plist"]];
    if (!map || !objc_getClass("ISConcreteIcon") || !objc_getClass("ISIcnsIcon")) { NSLog(@"tpsdocicons: no map or IconServices, not hooking"); return; }
    di_ext = map[@"ext"]; di_uti = map[@"uti"]; di_app = map[@"app"] ?: @{};
    di_badge = @{@"com.apple.icon-decoration.badge.locked": @"doc-CoreTypes-LockedBadgeIcon.icns", @"com.apple.icon-decoration.system.alias": @"doc-CoreTypes-AliasBadgeIcon.icns",
                 @"com.apple.icon-decoration.badge.private-folder": @"doc-CoreTypes-PrivateFolderBadgeIcon.icns", @"com.apple.icon-decoration.badge.drop-folder": @"doc-CoreTypes-DropFolderBadgeIcon.icns"};
    di_vol = @{@"com.apple.iokit.IOStorageFamily/Internal": @"doc-IOStorageFamily-Internal.icns", @"com.apple.iokit.IOStorageFamily/External": @"doc-IOStorageFamily-External.icns",
               @"com.apple.iokit.IOStorageFamily/Removable": @"doc-IOStorageFamily-Removable.icns", @"com.apple.iokit.IOCDStorageFamily/CD": @"doc-IOCDStorageFamily-CD.icns",
               @"com.apple.iokit.IOCDStorageFamily/CD-R": @"doc-IOCDStorageFamily-CD-R.icns", @"com.apple.iokit.IOCDStorageFamily/CD-RW": @"doc-IOCDStorageFamily-CD-RW.icns",
               @"'srvr'": @"doc-CoreTypes-GenericFileServerIcon.icns", @"device": @"doc-CoreTypes-com.apple.macbookpro-15-unibody.icns"};   // disk images = Removable, as SL
    di_icons = [NSMutableDictionary new];
    @try { ZKSwizzle(TPS_DocIcon, ISConcreteIcon); ZKSwizzle(TPS_DocIconFactory, ISIconFactory); }
    @catch (NSException *e) { NSLog(@"tpsdocicons: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsdocicons: hooked (%lu extensions, %lu UTIs, %lu apps, %lu badges, %lu volumes)", (unsigned long)di_ext.count, (unsigned long)di_uti.count, (unsigned long)di_app.count, (unsigned long)di_badge.count, (unsigned long)di_vol.count);
}

// ---- audio previews: SL QuickLook's Generic Artwork (a black tile) unless the file carries its own artwork, as SL's Audio.qlgenerator did ----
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
    CGFloat t = round(side * (CGFloat)CGImageGetWidth(tile) / src);                      // SL frames it: 14 of 16, 28 of 32, 116 of 128, 464 of 512
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake(round((w - t) / 2), round((h - t) / 2), t, t), tile);
    CGImageRef img = c ? CGBitmapContextCreateImage(c) : NULL;
    if (c) CGContextRelease(c);
    CGImageRelease(tile);
    if (!img) return NULL;
    os_unfair_lock_lock(&lock); id kept = cache[key]; if (!kept) cache[key] = kept = (__bridge id)img; os_unfair_lock_unlock(&lock);   // a racing miss keeps the first: replacing frees an image another thread is drawing
    CGImageRelease(img);
    return (__bridge CGImageRef)kept;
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
// ---- PDFs: SL's icon-mode thumbnail (QuickLook.framework art, geometry from SL's own 512/128 output): page 1 under a soft
// shadow, its top-right corner curled, SL's comb binder down the left when there's more than one page ----
static CGImageRef dt_png(NSString *name) {
    static NSMutableDictionary *cache; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lock); if (!cache) cache = [NSMutableDictionary new]; id hit = cache[name]; os_unfair_lock_unlock(&lock);
    if (hit) return (__bridge CGImageRef)hit;
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:[di_dir stringByAppendingPathComponent:[name stringByAppendingString:@".png"]]], NULL);
    CGImageRef img = s ? CGImageSourceCreateImageAtIndex(s, 0, NULL) : NULL;
    if (s) CFRelease(s);
    if (!img) return NULL;
    os_unfair_lock_lock(&lock); id kept = cache[name]; if (!kept) cache[name] = kept = (__bridge id)img; os_unfair_lock_unlock(&lock);   // as dt_generic_art: first one wins
    CGImageRelease(img);
    return (__bridge CGImageRef)kept;
}
CGImageRef tps_pdf_icon(CGPDFDocumentRef doc, size_t first, size_t w, size_t h, BOOL *pages) {   // +1; page `first` (0-based) in front, the next behind; *pages = more than one
    if (!di_dir) di_dir = @"/private/var/ammonia/core/tweaks/TenPointSix.bundle/Contents/Resources";   // Quick Look's service: no docicons_install there
    size_t count = doc ? CGPDFDocumentGetNumberOfPages(doc) : 0;
    CGPDFPageRef pg = first < count ? CGPDFDocumentGetPage(doc, first + 1) : NULL;
    if (!pg) return NULL;
    BOOL multi = count > 1;
    if (pages) *pages = multi;
    CGRect box = CGPDFPageGetBoxRect(pg, kCGPDFCropBox);
    CGFloat side = MIN(w, h), s = side / 512;
    size_t ref = side <= 16 ? 16 : side <= 32 ? 32 : side <= 128 ? 128 : 512;
    CGFloat k = side / ref;                                             // SL's art for the next size up, scaled
    CGFloat availH = side - 37 * s, availW = side - 88 * s;             // SL 512: page top 13, bottom room 24, binder room left
    CGFloat ph = availH, pw = ph * box.size.width / box.size.height;
    if (pw > availW) { pw = availW; ph = pw * box.size.height / box.size.width; }
    CGFloat strip = multi ? round(8 * s) : 0;                           // SL: the pages behind show as an 8-px edge on the right
    CGRect page = CGRectMake(round((w - pw - strip) / 2), round(h - 13 * s - ph - (availH - ph) / 2), round(pw), round(ph));   // CG: y up
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return NULL;
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGImageRef curl = dt_png([NSString stringWithFormat:@"ql-pagecurl-%zu", ref]), mask = dt_png([NSString stringWithFormat:@"ql-pagecurl-mask-%zu", ref]);
    CGRect cr = curl ? CGRectMake(CGRectGetMaxX(page) - CGImageGetWidth(curl) * k, CGRectGetMaxY(page) - CGImageGetHeight(curl) * k, CGImageGetWidth(curl) * k, CGImageGetHeight(curl) * k) : CGRectZero;
    void (^draw)(CGPDFPageRef) = ^(CGPDFPageRef p) {
        CGRect b = CGPDFPageGetBoxRect(p, kCGPDFCropBox);
        CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillRect(c, page);
        CGContextSaveGState(c);
        CGContextClipToRect(c, page);
        CGContextTranslateCTM(c, page.origin.x, page.origin.y);
        CGContextScaleCTM(c, page.size.width / b.size.width, page.size.height / b.size.height);
        CGContextTranslateCTM(c, -b.origin.x, -b.origin.y);
        CGContextDrawPDFPage(c, p);
        CGContextRestoreGState(c);
    };
    CGColorSpaceRef gs = CGColorSpaceCreateDeviceGray();
    CGColorRef shadow = CGColorCreateSRGB(0, 0, 0, 0.5);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -2 * s), 5 * s, shadow);
    CGColorRelease(shadow);
    CGContextBeginTransparencyLayer(c, NULL);                           // the whole stack casts one shadow
    if (multi) {
        CGGradientRef edge = CGGradientCreateWithColorComponents(gs, (CGFloat[]){0.68, 1, 0.95, 1}, (CGFloat[]){0, 1}, 2);
        CGContextSaveGState(c);
        CGContextClipToRect(c, CGRectMake(CGRectGetMaxX(page), page.origin.y, strip, page.size.height));
        CGContextDrawLinearGradient(c, edge, CGPointMake(CGRectGetMaxX(page), 0), CGPointMake(CGRectGetMaxX(page) + strip, 0), 0);
        CGContextRestoreGState(c);
        CGGradientRelease(edge);
        if (first + 2 <= count) draw(CGPDFDocumentGetPage(doc, first + 2));   // the next page shows under the curl
    }
    CGContextBeginTransparencyLayer(c, NULL);                           // page 1: SL's tone (230 at the top to white), corner cut for the curl
    draw(pg);
    CGContextSaveGState(c);
    CGContextClipToRect(c, page);
    CGContextSetBlendMode(c, kCGBlendModeMultiply);
    CGGradientRef grad = CGGradientCreateWithColorComponents(gs, (CGFloat[]){0.90, 1, 1, 1}, (CGFloat[]){0, 1}, 2);
    CGContextDrawLinearGradient(c, grad, CGPointMake(0, CGRectGetMaxY(page)), CGPointMake(0, CGRectGetMinY(page)), 0);
    CGGradientRelease(grad);
    CGContextRestoreGState(c);
    if (mask) { CGContextSetBlendMode(c, kCGBlendModeDestinationOut); CGContextDrawImage(c, cr, mask); CGContextSetBlendMode(c, kCGBlendModeNormal); }
    CGContextEndTransparencyLayer(c);
    CGContextEndTransparencyLayer(c);
    CGColorSpaceRelease(gs);
    CGContextSetShadowWithColor(c, CGSizeZero, 0, NULL);
    if (curl) CGContextDrawImage(c, cr, curl);
    CGImageRef tile = multi ? dt_png([NSString stringWithFormat:@"ql-binder-%zu", ref]) : NULL;
    if (tile) {
        CGFloat tw = CGImageGetWidth(tile) * k, th = CGImageGetHeight(tile) * k, x = CGRectGetMinX(page) - round(0.62 * tw);
        int n = (int)((page.size.height - 0.3 * th) / th);              // SL 512: 11 rings, 7 px under the page top to 6 above its foot
        for (int i = 1; i <= n; i++) CGContextDrawImage(c, CGRectMake(x, round(CGRectGetMaxY(page) - 0.167 * th - i * th), tw, round(th)), tile);
    }
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}
static CGImageRef dt_pdf_icon(NSURL *u, size_t w, size_t h, BOOL *pages) {   // +1: the file's first page, for Finder's thumbnails
    CGPDFDocumentRef doc = u.isFileURL ? CGPDFDocumentCreateWithURL((__bridge CFURLRef)u) : NULL;
    CGImageRef img = doc ? tps_pdf_icon(doc, 0, w, h, pages) : NULL;
    if (doc) CGPDFDocumentRelease(doc);
    return img;
}

static id dt_rep(id request, CGImageRef (^art)(size_t w, size_t h), const int *inlineMode) {   // art: +1; inlineMode NULL = audio (full rect, empty metadata), else Quick Look's own: zero rect, metadata only for paging (3), none for 0
    SEL ss = sel_registerName("size"), sc = sel_registerName("scale");
    SEL init = sel_registerName("initWithThumbnailType:iconFlavor:CGImage:scale:contentRect:generatedProperties:");
    Class R = objc_getClass("QLThumbnailRepresentation"), M = objc_getClass("QLThumbnailMetadata");
    if (![R instancesRespondToSelector:init] || ![request respondsToSelector:ss] || ![request respondsToSelector:sc]) return nil;
    CGSize pt = ((CGSize (*)(id, SEL))objc_msgSend)(request, ss);
    CGFloat k = ((CGFloat (*)(id, SEL))objc_msgSend)(request, sc); if (k <= 0) k = 1;
    CGImageRef img = art((size_t)ceil(pt.width * k), (size_t)ceil(pt.height * k));
    if (!img) return nil;
    CGRect r = inlineMode ? CGRectZero : CGRectMake(0, 0, CGImageGetWidth(img) / k, CGImageGetHeight(img) / k);
    id md = M && (!inlineMode || *inlineMode) ? [M new] : nil;
    if (md && inlineMode) ((void (*)(id, SEL, int))objc_msgSend)(md, sel_registerName("setInlinePreviewMode:"), *inlineMode);   // 3 = Finder's page buttons
    id rep = ((id (*)(id, SEL, NSInteger, int, CGImageRef, double, CGRect, id))objc_msgSend)([R alloc], init, 2, 0, img, k, r, md);   // 2 = a thumbnail
    CGImageRelease(img);
    return rep;
}

static BOOL dt_wanted(id request, BOOL *isPDF) {                                        // audio, or a PDF asked for as an icon (previews stay plain)
    static id audio, pdf; static dispatch_once_t once;
    dispatch_once(&once, ^{ Class T = objc_getClass("UTType"); SEL ti = sel_registerName("typeWithIdentifier:");
        audio = ((id (*)(id, SEL, id))objc_msgSend)(T, ti, @"public.audio"); pdf = ((id (*)(id, SEL, id))objc_msgSend)(T, ti, @"com.adobe.pdf"); });
    SEL ct = sel_registerName("contentType"), conf = sel_registerName("conformsToType:"), im = sel_registerName("iconMode");
    id type = audio && [request respondsToSelector:ct] ? ((id (*)(id, SEL))objc_msgSend)(request, ct) : nil;
    BOOL isAudio = [type respondsToSelector:conf] && ((BOOL (*)(id, SEL, id))objc_msgSend)(type, conf, audio);
    *isPDF = !isAudio && pdf && [type respondsToSelector:conf] && ((BOOL (*)(id, SEL, id))objc_msgSend)(type, conf, pdf)
          && [request respondsToSelector:im] && ((BOOL (*)(id, SEL))objc_msgSend)(request, im);
    return isAudio || *isPDF;
}
static id dt_sl_rep(id request, BOOL isPDF) {                                             // SL's representation, nil = Quick Look's own (the file's artwork, or no SL tile)
    SEL fu = sel_registerName("fileURL");
    NSURL *u = [request respondsToSelector:fu] ? ((id (*)(id, SEL))objc_msgSend)(request, fu) : nil;
    if (isPDF) {
        __block int mode = 0;
        @try { return dt_rep(request, ^CGImageRef(size_t w, size_t h) { BOOL many = NO; CGImageRef i = dt_pdf_icon(u, w, h, &many); mode = many ? 3 : 0; return i; }, &mode); } @catch (NSException *e) { return nil; }
    }
    BOOL art = NO;
    @try { art = dt_has_artwork(u); } @catch (NSException *e) { art = NO; }
    return art ? nil : dt_rep(request, ^CGImageRef(size_t w, size_t h) { return CGImageRetain(dt_generic_art(w, h)); }, NULL);
}

@interface TPS_DocThumbs : NSObject @end
@implementation TPS_DocThumbs
- (void)generateBestRepresentationForRequest:(id)request completionHandler:(void (^)(id, NSError *))done {   // Finder's icons
    BOOL isPDF = NO;
    static int off = -1; if (off < 0) off = tps_skip("docthumbs-async");                // bisect: this override out of the way
    if (off || !done || !dt_wanted(request, &isPDF)) { ZKOrig(void, request, done); return; }
    ZKIMP orig = ZKOriginalImplementation(self, _cmd, __PRETTY_FUNCTION__);
    SEL sel = _cmd;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{                   // never answer synchronously: Finder holds its thumbnail lock across this call
        id rep = dt_sl_rep(request, isPDF);
        if (rep) done(rep, nil); else ((void (*)(id, SEL, id, id))orig)(self, sel, request, done);
    });
}
- (void)synchronousGenerateThumbnailForRequest:(id)request updateHandler:(void (^)(id))update statusHandler:(void (^)(id))status completionHandler:(void (^)(id, NSError *))done {   // the Dock's stack items (QLThumbnailImageCreate, off its main thread)
    BOOL isPDF = NO;
    static int off = -1; if (off < 0) off = tps_skip("docthumbs-sync");                 // bisect: this override out of the way
    id rep = !off && done && dt_wanted(request, &isPDF) ? dt_sl_rep(request, isPDF) : nil;
    if (rep) done(rep, nil); else ZKOrig(void, request, update, status, done);
}
@end

void docthumbs_install(void) {                                                           // Finder (async entry) and the Dock (the sync one)
    if (!di_ext) return;
    dlopen("/System/Library/Frameworks/QuickLookThumbnailing.framework/QuickLookThumbnailing", RTLD_LAZY);
    Class g = objc_getClass("QLThumbnailGenerator");
    Method m = g ? class_getInstanceMethod(g, sel_registerName("generateBestRepresentationForRequest:completionHandler:")) : NULL;
    Method s = g ? class_getInstanceMethod(g, sel_registerName("synchronousGenerateThumbnailForRequest:updateHandler:statusHandler:completionHandler:")) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), "v32@0:8@16@?24") || !s || strcmp(method_getTypeEncoding(s), "v48@0:8@16@?24@?32@?40") || !objc_getClass("UTType") || !objc_getClass("QLThumbnailRepresentation")) {
        NSLog(@"tpsdocicons: no thumbnail hook point (%s / %s), audio previews stay Sequoia's", m ? method_getTypeEncoding(m) : "-", s ? method_getTypeEncoding(s) : "-"); return; }
    @try { NSLog(@"tpsdocicons: audio previews + PDF icons %@", ZKSwizzle(TPS_DocThumbs, QLThumbnailGenerator) ? @"hooked" : @"FAILED"); }
    @catch (NSException *x) { NSLog(@"tpsdocicons: thumbnail hook threw %@: %@", x.name, x.reason); }
}
