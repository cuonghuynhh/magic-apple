#import "include/AirPods.h"
#import <objc/message.h>

int PBListeningMode(id device) {
    SEL sel = @selector(listeningMode);
    if (!device || ![device respondsToSelector:sel]) return 0;
    return ((int (*)(id, SEL))objc_msgSend)(device, sel);
}

void PBSetListeningMode(id device, int mode) {
    SEL sel = @selector(setListeningMode:);
    if (!device || ![device respondsToSelector:sel]) return;
    ((void (*)(id, SEL, int))objc_msgSend)(device, sel, mode);
}

unsigned PBListeningModeConfigs(id device) {
    SEL sel = @selector(listeningModeConfigs);
    if (!device || ![device respondsToSelector:sel]) return 0;
    return ((unsigned (*)(id, SEL))objc_msgSend)(device, sel);
}

int PBDeviceProductID(id device) {
    SEL sel = @selector(productID);
    if (!device || ![device respondsToSelector:sel]) return -1;
    return ((int (*)(id, SEL))objc_msgSend)(device, sel);
}

static BOOL PBBoolProp(id device, SEL sel) {
    if (!device || ![device respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(device, sel);
}

BOOL PBIsAppleAudioDevice(id device) {
    if (!PBBoolProp(device, @selector(isAppleDevice))) return NO;
    int pid = PBDeviceProductID(device);
    return pid >= 0x2000 && pid <= 0x20FF;
}
