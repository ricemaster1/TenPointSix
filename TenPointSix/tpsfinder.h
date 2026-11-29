#pragma once
#import <Cocoa/Cocoa.h>

// Finder's surfaces (each a no-op outside Finder). The pieces meant to go global later keep their own headers: titlebar.h, growbox.h.
void imagekit_install(void);     // the gallery swizzles
void columnview_install(void);   // SL column view
void infowindow_install(void);   // SL Get Info body
void bottombar_install(void);    // SL path bar + status bar in browser windows
void sidebar_install(void);      // SL sidebar in browser windows
void toolbar_install(void);      // SL toolbar items + toolbar pill in browser windows
void listview_install(void);     // SL list view
void quicklook_install(void);    // SL Quick Look panel
void scopebar_install(void);     // SL search scope bar
void connecting_install(void);   // SL "Connecting to Server" window (Cmd-K)
void connectto_install(void);    // SL "Connect to Server" dialog (Cmd-K)
void aboutmac_install(void);     // SL's About This Mac (System Information)
void stacks_install(void);       // SL Dock stacks (the Dock)
void docktiles_install(void);    // SL's iCal Dock tile (com.apple.dock.extra)

NSArray<NSURL *> *tps_browser_selected_urls(id browserViewController);   // Finder's selected nodes as file URLs
void tps_dump_window(NSWindow *w);                                         // debug: the window's view tree to the log
void tl_browse_animate(NSWindow *w, BOOL show, CGFloat side, CGFloat (^apply)(void));   // SL's pill motion (harness too): apply makes the change, returns the height it adds/frees
