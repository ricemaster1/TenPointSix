#import <Cocoa/Cocoa.h>
#import "ZKSwizzle.h"

static NSString *const kPlaceholderID = @"TPS.imagekit.placeholder";

ZKSwizzleInterface(TPS_TGalleryCollectionViewController, TGalleryCollectionViewController, NSObject)
@implementation TPS_TGalleryCollectionViewController

- (void)configureView {
    ZKOrig(void);
    @try {
        NSView *host = [(NSViewController *)self view];
        if (!host) return;
        for (NSView *sub in host.subviews)
            if ([sub.identifier isEqualToString:kPlaceholderID]) return;
        NSView *ph = [[NSView alloc] initWithFrame:host.bounds];
        ph.identifier = kPlaceholderID;
        ph.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        ph.wantsLayer = YES;
        ph.layer.backgroundColor = [NSColor systemPinkColor].CGColor;
        [host addSubview:ph positioned:NSWindowAbove relativeTo:nil];
    } @catch (__unused NSException *e) {}
}

@end

void imagekit_install(void) {
    if (!NSClassFromString(@"TGalleryCollectionViewController")) return;
    ZKSwizzleClass(TPS_TGalleryCollectionViewController);
}
