#ifndef PRIVATE_BRIDGE_H
#define PRIVATE_BRIDGE_H

#import <Foundation/Foundation.h>

typedef struct {
    int32_t id;
    int32_t state;
    float x;
    float y;
    float size;
    float density;
} PBTouch;

typedef void (*PBFrameHandler)(void *device, const PBTouch *touches, int count, double timestamp, void *ctx);

bool PBMultitouchAvailable(void);
CFArrayRef PBCopyDevices(void);                        // MTDeviceCreateList
bool PBDeviceIsBuiltIn(void *device);
bool PBDeviceGetSizeMM(void *device, double *w, double *h);   // MTDeviceGetSensorSurfaceDimensions (1/100 mm)
uint64_t PBDeviceGetID(void *device);
int32_t PBDeviceGetFamilyID(void *device);
void PBDeviceStart(void *device, PBFrameHandler handler, void *ctx);
void PBDeviceStop(void *device);

// Scroll events: the embedded IOHIDEvent (what apps actually read) and
// the HID sender ID used for mouse/trackpad attribution.
CFTypeRef PBCopyScrollHIDEvent(CFTypeRef cgevent);   // retained IOHIDEvent; NULL if unavailable
uint64_t PBHIDSenderID(CFTypeRef hid);
double PBHIDGetScroll(CFTypeRef hid, int axis);      // axis 1 = ScrollY, 2 = ScrollX (logging)

#import "TouchBarPrivate.h"
#import "smc.h"
#import "Sensors.h"
#import "AirPods.h"

#endif
