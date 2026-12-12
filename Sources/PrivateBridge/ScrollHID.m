#import "PrivateBridge.h"
#import <dlfcn.h>

// Apps read the IOHIDEvent embedded in a scroll CGEvent — negating the
// CGEvent fields alone doesn't reach them. All symbols are resolved at
// runtime; any miss degrades the feature, never crashes.
//
// Private field constants (kIOHIDEventTypeScroll = 6 << 16 | axis):
#define PB_SCROLL_X 0x60000
#define PB_SCROLL_Y 0x60001

typedef CFTypeRef (*CopyIOHIDEventFn)(CFTypeRef);
typedef double (*HIDGetFloatFn)(CFTypeRef, uint32_t);
typedef uint64_t (*HIDGetSenderIDFn)(CFTypeRef);
static CopyIOHIDEventFn pCopy;
static HIDGetFloatFn pGet;
static HIDGetSenderIDFn pSender;

static void *sym(void *h, const char *name) {
    void *s = h ? dlsym(h, name) : NULL;
    return s ? s : dlsym(RTLD_DEFAULT, name);
}

static bool loadScrollHID(void) {
    static dispatch_once_t once;
    static bool ok;
    dispatch_once(&once, ^{
        void *cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW);
        void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        pCopy = (CopyIOHIDEventFn)sym(cg, "CGEventCopyIOHIDEvent");
        pGet = (HIDGetFloatFn)sym(io, "IOHIDEventGetFloatValue");
        pSender = (HIDGetSenderIDFn)sym(io, "IOHIDEventGetSenderID");
        ok = pCopy && pSender;   // pGet optional (logging only)
    });
    return ok;
}

// Returns a retained IOHIDEventRef for the scroll CGEvent, or NULL when
// unavailable. Writing fields into it affects the CGEvent. Caller CFReleases.
CFTypeRef PBCopyScrollHIDEvent(CFTypeRef cgevent) {
    if (!loadScrollHID()) return NULL;
    return pCopy(cgevent);
}

uint64_t PBHIDSenderID(CFTypeRef hid) {
    return (hid && pSender) ? pSender(hid) : 0;
}

double PBHIDGetScroll(CFTypeRef hid, int axis) {
    if (!hid || !pGet) return 0;
    return pGet(hid, axis == 1 ? PB_SCROLL_Y : PB_SCROLL_X);
}
