#ifndef skylight_h
#define skylight_h

#import <CoreFoundation/CoreFoundation.h>

extern int SLMainConnectionID(void);
extern CFArrayRef SLSCopyManagedDisplaySpaces(int cid);

#endif
