#import "include/AirPods.h"
#import <objc/message.h>

int PBDeviceProductID(id device) {
    SEL sel = @selector(productID);
    if (!device || ![device respondsToSelector:sel]) return -1;
    return ((int (*)(id, SEL))objc_msgSend)(device, sel);
}
