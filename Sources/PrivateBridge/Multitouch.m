#import "PrivateBridge.h"
#import <dlfcn.h>
#import <os/lock.h>

// Raw MTTouch layout (64-bit, widely used by MTMR/BTT-style tools).
typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;
    int32_t state;
    int32_t fingerID;
    int32_t handID;
    struct { float x, y; } pos, vel;    // normalized
    float size;
    int32_t zero1;
    float angle, majorAxis, minorAxis;
    struct { float x, y; } apos, avel;  // absolute
    int32_t zero2[2];
    float density;
} MTTouch;

typedef void (*MTContactFrameCallback)(void *device, MTTouch *data, int num, double timestamp, int frame);

static CFArrayRef (*pMTDeviceCreateList)(void);
static bool (*pMTDeviceIsBuiltIn)(void *);
static int (*pMTDeviceGetSensorSurfaceDimensions)(void *, int *, int *);
static int (*pMTDeviceGetDeviceID)(void *, uint64_t *);
static int (*pMTDeviceGetFamilyID)(void *, int32_t *);
static void (*pMTRegisterContactFrameCallback)(void *, MTContactFrameCallback);
static void (*pMTUnregisterContactFrameCallback)(void *, MTContactFrameCallback);
static int (*pMTDeviceStart)(void *, int);
static void (*pMTDeviceStop)(void *);

static bool loadMultitouch(void) {
    static dispatch_once_t once;
    static bool ok;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW);
        if (!h) { ok = false; return; }
        pMTDeviceCreateList = dlsym(h, "MTDeviceCreateList");
        pMTDeviceIsBuiltIn = dlsym(h, "MTDeviceIsBuiltIn");
        pMTDeviceGetSensorSurfaceDimensions = dlsym(h, "MTDeviceGetSensorSurfaceDimensions");
        pMTDeviceGetDeviceID = dlsym(h, "MTDeviceGetDeviceID");
        pMTDeviceGetFamilyID = dlsym(h, "MTDeviceGetFamilyID");
        pMTRegisterContactFrameCallback = dlsym(h, "MTRegisterContactFrameCallback");
        pMTUnregisterContactFrameCallback = dlsym(h, "MTUnregisterContactFrameCallback");
        pMTDeviceStart = dlsym(h, "MTDeviceStart");
        pMTDeviceStop = dlsym(h, "MTDeviceStop");
        ok = pMTDeviceCreateList && pMTDeviceGetSensorSurfaceDimensions &&
             pMTRegisterContactFrameCallback && pMTDeviceStart && pMTDeviceStop;
    });
    return ok;
}

#define PB_MAX_DEVICES 8
static struct { void *device; PBFrameHandler handler; void *ctx; } gDevices[PB_MAX_DEVICES];
static int gDeviceCount = 0;
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;

static void mtCallback(void *device, MTTouch *data, int num, double timestamp, int frame) {
    PBFrameHandler handler = NULL;
    void *ctx = NULL;
    os_unfair_lock_lock(&gLock);
    for (int i = 0; i < gDeviceCount; i++) {
        if (gDevices[i].device == device) { handler = gDevices[i].handler; ctx = gDevices[i].ctx; break; }
    }
    os_unfair_lock_unlock(&gLock);
    if (!handler) return;

    PBTouch touches[32];
    int count = 0;
    for (int i = 0; i < num && count < 32; i++) {
        MTTouch *t = &data[i];
        if (t->state != 3 && t->state != 4) continue;   // make-touch / touching only
        touches[count].id = t->identifier;
        touches[count].state = t->state;
        touches[count].x = t->pos.x;
        touches[count].y = t->pos.y;
        touches[count].size = t->size;
        touches[count].density = t->density;
        count++;
    }
    handler(device, touches, count, timestamp, ctx);
}

bool PBMultitouchAvailable(void) { return loadMultitouch(); }

CFArrayRef PBCopyDevices(void) {
    if (!loadMultitouch()) return NULL;
    return pMTDeviceCreateList ? pMTDeviceCreateList() : NULL;
}

bool PBDeviceIsBuiltIn(void *device) {
    return pMTDeviceIsBuiltIn ? pMTDeviceIsBuiltIn(device) : false;
}

bool PBDeviceGetSizeMM(void *device, double *w, double *h) {
    int wi = 0, hi = 0;
    if (!pMTDeviceGetSensorSurfaceDimensions) return false;
    if (pMTDeviceGetSensorSurfaceDimensions(device, &wi, &hi) != 0 || wi <= 0 || hi <= 0) return false;
    *w = wi / 100.0;
    *h = hi / 100.0;
    return true;
}

uint64_t PBDeviceGetID(void *device) {
    uint64_t out = 0;
    if (pMTDeviceGetDeviceID) pMTDeviceGetDeviceID(device, &out);
    return out;
}

int32_t PBDeviceGetFamilyID(void *device) {
    int32_t out = 0;
    if (pMTDeviceGetFamilyID) pMTDeviceGetFamilyID(device, &out);
    return out;
}

void PBDeviceStart(void *device, PBFrameHandler handler, void *ctx) {
    if (!loadMultitouch() || !device) return;
    pMTRegisterContactFrameCallback(device, mtCallback);
    if (pMTDeviceStart(device, 0) != 0) {
        if (pMTUnregisterContactFrameCallback) pMTUnregisterContactFrameCallback(device, mtCallback);
        return;
    }
    // Keep our own reference so the MultitouchSupport thread's release is
    // never the last one racing our stop.
    CFRetain(device);
    os_unfair_lock_lock(&gLock);
    if (gDeviceCount < PB_MAX_DEVICES) {
        gDevices[gDeviceCount++] = (typeof(gDevices[0])){ device, handler, ctx };
    }
    os_unfair_lock_unlock(&gLock);
}

void PBDeviceStop(void *device) {
    if (!device) return;
    // No-op unless the device is in our table — never stop/release twice.
    bool found = false;
    os_unfair_lock_lock(&gLock);
    for (int i = 0; i < gDeviceCount; i++) {
        if (gDevices[i].device == device) {
            gDevices[i] = gDevices[--gDeviceCount];
            found = true;
            break;
        }
    }
    os_unfair_lock_unlock(&gLock);
    if (!found) return;
    if (pMTUnregisterContactFrameCallback) pMTUnregisterContactFrameCallback(device, mtCallback);
    if (pMTDeviceStop) pMTDeviceStop(device);
    CFRelease(device);
}
