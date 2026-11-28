#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import "ZKSwizzle.h"

@interface NSObject (TPSIcnsIcon) - (instancetype)initWithContentOfURL:(NSURL *)url; @end

// SL's document icons. IconServices draws a file's icon from an ISTagIcon (its extension) or an ISTypeIcon (its UTI);
// both render through -[ISConcreteIcon imageForImageDescriptor:] and friends. When docicons.plist (built from SL's apps'
// CFBundleDocumentTypes) maps the extension / UTI, the image comes from an ISIcnsIcon of SL's .icns instead.

static NSDictionary *di_ext, *di_uti;
static NSString *di_dir;
static NSMutableDictionary *di_icons;
static os_unfair_lock di_lock = OS_UNFAIR_LOCK_INIT;
static int di_logged;

static id di_sl(id icon) {
    static Class tagC, typeC;
    if (!tagC) { tagC = objc_getClass("ISTagIcon"); typeC = objc_getClass("ISTypeIcon"); }
    Class c = object_getClass(icon);
    NSString *file = nil, *key = nil;
    if (c == tagC) {
        NSString *cls = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tagClass"));
        if (![cls isEqual:@"public.filename-extension"]) return nil;
        key = [((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("tag")) lowercaseString];
        file = key ? di_ext[key] : nil;
    } else if (c == typeC) {
        key = ((id (*)(id, SEL))objc_msgSend)(icon, sel_registerName("type"));
        file = key ? di_uti[key] : nil;
    }
    if (!file) return nil;
    os_unfair_lock_lock(&di_lock);
    id sl = di_icons[file];
    if (!sl) {
        NSString *p = [di_dir stringByAppendingPathComponent:file];                     // unreadable (mid-deploy, a bad plist entry): Sequoia's icon this time, retried next time
        if ([NSFileManager.defaultManager isReadableFileAtPath:p]) sl = [[objc_getClass("ISIcnsIcon") alloc] initWithContentOfURL:[NSURL fileURLWithPath:p]];
        if (sl) di_icons[file] = sl;
        if (di_logged < 12) { di_logged++; NSLog(@"tpsdocicons: %@ %@ → %@%@", c == tagC ? @"tag" : @"type", key, file, sl ? @"" : @" unreadable"); }
    }
    os_unfair_lock_unlock(&di_lock);
    return sl;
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
@end

void docicons_install(void) {
    const char *art = getenv("TPS_ART");   // harness only
    di_dir = art ? @(art) : @"/private/var/ammonia/core/tweaks/TenPointSix.bundle/Contents/Resources";
    NSDictionary *map = [NSDictionary dictionaryWithContentsOfFile:[di_dir stringByAppendingPathComponent:@"docicons.plist"]];
    if (!map || !objc_getClass("ISConcreteIcon") || !objc_getClass("ISIcnsIcon")) { NSLog(@"tpsdocicons: no map or IconServices, not hooking"); return; }
    di_ext = map[@"ext"]; di_uti = map[@"uti"];
    di_icons = [NSMutableDictionary new];
    @try { ZKSwizzle(TPS_DocIcon, ISConcreteIcon); }
    @catch (NSException *e) { NSLog(@"tpsdocicons: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsdocicons: hooked (%lu extensions, %lu UTIs)", (unsigned long)di_ext.count, (unsigned long)di_uti.count);
}
