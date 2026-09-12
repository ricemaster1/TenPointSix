#pragma once
#import <Cocoa/Cocoa.h>

void titlebar_install(void);   // SL window chrome (no-op outside Finder)
NSString *tb_kind(NSWindow *w);   // @"unified" browser, @"plain" Info, nil otherwise
