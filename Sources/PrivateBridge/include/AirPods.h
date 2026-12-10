#ifndef AIRPODS_BRIDGE_H
#define AIRPODS_BRIDGE_H

#import <Foundation/Foundation.h>

// Private listening-mode selectors on IOBluetoothDevice. Every wrapper
// checks respondsToSelector: and fails soft — 0 / NO means unsupported.

/// 0=idle/unknown, 1=off 2=noiseCancellation 3=transparency 4=adaptive.
int PBListeningMode(id device);

/// Sets the listening mode (void return — verify via readback).
void PBSetListeningMode(id device, int mode);

/// Raw `listeningModeConfigs` bitmask (press-and-hold cycle set), or 0.
unsigned PBListeningModeConfigs(id device);

/// Private `productID` property (e.g. 0x201B), or -1 if unavailable.
int PBDeviceProductID(id device);

/// YES if the device is an Apple audio product: `isAppleDevice` and a
/// productID in the 0x20xx family (AirPods, Beats). Other paired Apple
/// peripherals (trackpads, keyboards) respond to the mode selectors too
/// but have 0x02xx/0x03xx product IDs.
BOOL PBIsAppleAudioDevice(id device);

#endif
