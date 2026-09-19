#pragma once
#import <Foundation/Foundation.h>

void imagekit_install(void);   // install the gallery swizzles (no-op outside Finder)
NSArray<NSURL *> *tps_browser_selected_urls(id browserViewController);   // Finder's selected nodes as file URLs
NSURL *tps_url_for_sidebar_item(id item);   // a sidebar row's item as its target's file URL (nil for virtual items)
