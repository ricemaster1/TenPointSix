#pragma once
#import <Cocoa/Cocoa.h>

void imagekit_install(void);
void columnview_install(void);
void dates_install(void);
void infowindow_install(void);
void bottombar_install(void);
void sidebar_install(void);
void toolbar_install(void);
void listview_install(void);
void criteriasheet_install(void);
void quicklook_install(void);
void scopebar_install(void);
void connecting_install(void);
void connectto_install(void);
void savesheet_install(void);
void labels_install(void);
void savepanel_install(void);
void aboutmac_install(void);
void stacks_install(void);
void bar_install(void);
void beachball_install(void);
void docktiles_install(void);
void qlpdf_install(void);
void qlbuttons_install(void);
void dockmenu_install(void);
void osd_install(void);
void netauth_install(void);

NSArray<NSURL *> *tps_browser_selected_urls(id browserViewController);
void tps_dump_window(NSWindow *w);
void tl_browse_animate(NSWindow *w, BOOL show, CGFloat side, CGFloat (^apply)(void));
BOOL iw_criteria_sheet(NSWindow *w);
BOOL ss_save_sheet(NSWindow *w);
BOOL ss_service_sheet(NSWindow *w);
