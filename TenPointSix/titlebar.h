#pragma once
#import <Cocoa/Cocoa.h>

void titlebar_install(void);   // SL window chrome
NSString *tb_kind(NSWindow *w);   // @"unified" browser, @"plain" Info, @"app" / @"app-toolbar" any app's titled window, nil otherwise
BOOL tb_finder(NSWindow *w);      // Finder's browser or Info window
