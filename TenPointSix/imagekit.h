#pragma once
#import <Foundation/Foundation.h>

void imagekit_install(void);   // install the gallery swizzles (no-op outside Finder)
NSArray<NSURL *> *tps_browser_selected_urls(id browserViewController);   // Finder's selected nodes as file URLs
