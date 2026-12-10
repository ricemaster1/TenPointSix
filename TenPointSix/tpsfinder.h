#pragma once
#import <Cocoa/Cocoa.h>

// Finder's surfaces (each a no-op outside Finder). The pieces meant to go global later keep their own headers: titlebar.h, growbox.h.
void imagekit_install(void);     // the gallery swizzles
void columnview_install(void);   // SL column view
void dates_install(void);        // SL date strings (every Finder date formatter)
void infowindow_install(void);   // SL Get Info body
void bottombar_install(void);    // SL path bar + status bar in browser windows
void sidebar_install(void);      // SL sidebar in browser windows
void toolbar_install(void);      // SL toolbar items + toolbar pill in browser windows
void listview_install(void);     // SL list view
void criteriasheet_install(void); // SL search "Other…" sheet (its attribute table)
void quicklook_install(void);    // SL Quick Look panel
void scopebar_install(void);     // SL search scope bar
void connecting_install(void);   // SL "Connecting to Server" window (Cmd-K)
void connectto_install(void);    // SL "Connect to Server" dialog (Cmd-K)
void savesheet_install(void);    // SL Save Search sheet: Finder's side (the accessory checkbox, square corners)
void labels_install(void);       // SL label picker in the File / Action / context menus (Finder's tag row)
void savepanel_install(void);    // SL Save Search sheet body (com.apple.appkit.xpc.openAndSavePanelService, Finder's panels only)
void aboutmac_install(void);     // SL's About This Mac (System Information)
void stacks_install(void);       // SL Dock stacks (the Dock)
void bar_install(void);          // SL's glass Dock bar: floor, separators, lights, reflections, baseline (the Dock; bottom only)
void beachball_install(void);    // SL's spinning wait cursor, registered system-wide by the Dock
void docktiles_install(void);    // SL's iCal Dock tile (com.apple.dock.extra)
void qlpdf_install(void);        // SL's scroller on Quick Look's PDF preview (QuickLookUIService)
void qlbuttons_install(void);    // SL's page buttons on an icon's inline preview (Finder's overlay, and QuickLookUIService's once a page is turned)
void dockmenu_install(void);     // SL's black Dock menus (DockHelper, in tpsmenubar.m)
void osd_install(void);          // SL's brightness/volume bezel (com.apple.OSDUIHelper)
void netauth_install(void);      // SL's network password dialog: NetAuthAgent's AuthDialog, Screen Sharing's VNC prompt

NSArray<NSURL *> *tps_browser_selected_urls(id browserViewController);   // Finder's selected nodes as file URLs
void tps_dump_window(NSWindow *w);                                         // debug: the window's view tree to the log
void tl_browse_animate(NSWindow *w, BOOL show, CGFloat side, CGFloat (^apply)(void));   // SL's pill motion (harness too): apply makes the change, returns the height it adds/frees
BOOL iw_criteria_sheet(NSWindow *w);   // the search bar's "Other..." attribute sheet (Finder's own window, not an XPC panel)
BOOL ss_save_sheet(NSWindow *w);        // Finder's Save Search panel (the client NSSavePanel)
BOOL ss_service_sheet(NSWindow *w);     // a sheet the panel service put on it (ViewBridge's rendezvous window: the Other… sheet)
