#ifndef AIRPODS_BRIDGE_H
#define AIRPODS_BRIDGE_H

#import <Foundation/Foundation.h>

/// Private `productID` property (e.g. 0x201B), or -1 if unavailable.
int PBDeviceProductID(id device);

#endif
