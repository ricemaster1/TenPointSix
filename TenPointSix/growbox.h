#pragma once

void growbox_install(void);   // SL grow box: the bottom-right grip is the only resize handle (no-op outside Finder)
@class NSWindow;
void growbox_refresh(NSWindow *w);   // re-pick the grip's style after a bar or scroller came or went
