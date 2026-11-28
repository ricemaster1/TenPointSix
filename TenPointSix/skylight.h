#ifndef skylight_h
#define skylight_h

// -framework SkyLight -framework CoreFoundation
#import <CoreFoundation/CoreFoundation.h>

extern int SLMainConnectionID(void);
extern CFArrayRef SLSCopyManagedDisplaySpaces(int cid);

#endif /* skylight_h */
