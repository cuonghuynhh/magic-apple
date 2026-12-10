#ifndef AIRPODS_BRIDGE_H
#define AIRPODS_BRIDGE_H

#import <Foundation/Foundation.h>

// Private listening-mode selectors on IOBluetoothDevice. Every wrapper
// checks respondsToSelector: and fails soft — 0 / NO means unsupported.

/// 1=off 2=noiseCancellation 3=transparency 4=adaptive; 0 = unsupported.
int PBListeningMode(id device);

/// Sets the listening mode. NO if the selector is missing.
BOOL PBSetListeningMode(id device, int mode);

/// Raw `listeningModeConfigs` bitmask (press-and-hold cycle set), or 0.
unsigned PBListeningModeConfigs(id device);

/// Private `productID` property (e.g. 0x201B), or -1 if unavailable.
int PBDeviceProductID(id device);

#endif
