#import "TouchBarPrivate.h"
#import <objc/message.h>
#import <dlfcn.h>

static void *dfrSym(const char *name) {
    return dlsym(RTLD_DEFAULT, name);
}

bool PBTouchBarAvailable(void) {
    return NSClassFromString(@"NSTouchBar") != nil;
}

static void callClassVoidII(Class cls, SEL sel, id a, id b) {
    if ([cls respondsToSelector:sel]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(cls, sel, a, b);
    }
}

static void callClassVoidI(Class cls, SEL sel, id a) {
    if ([cls respondsToSelector:sel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(cls, sel, a);
    }
}

void PBPresentSystemModal(NSTouchBar *bar, NSString *trayIdentifier) {
    Class tb = NSClassFromString(@"NSTouchBar");
    SEL sel = NSSelectorFromString(@"presentSystemModalTouchBar:systemTrayItemIdentifier:");
    if ([tb respondsToSelector:sel]) {
        callClassVoidII(tb, sel, bar, trayIdentifier);
        return;
    }
    callClassVoidII(tb, NSSelectorFromString(@"presentSystemModalFunctionBar:systemTrayItemIdentifier:"),
                    bar, trayIdentifier);
}

void PBMinimizeSystemModal(NSTouchBar *bar) {
    callClassVoidI(NSClassFromString(@"NSTouchBar"),
                   NSSelectorFromString(@"minimizeSystemModalTouchBar:"), bar);
}

void PBDismissSystemModal(NSTouchBar *bar) {
    callClassVoidI(NSClassFromString(@"NSTouchBar"),
                   NSSelectorFromString(@"dismissSystemModalTouchBar:"), bar);
}

void PBAddSystemTrayItem(NSTouchBarItem *item) {
    callClassVoidI(NSClassFromString(@"NSTouchBarItem"),
                   NSSelectorFromString(@"addSystemTrayItem:"), item);
}

void PBSetControlStripPresence(NSString *identifier, bool present) {
    typedef void (*Fn)(NSString *, BOOL);
    Fn f = (Fn)dfrSym("DFRElementSetControlStripPresenceForIdentifier");
    if (f) f(identifier, present ? YES : NO);
}

void PBShowsCloseBoxWhenFrontmost(bool show) {
    typedef void (*Fn)(BOOL);
    Fn f = (Fn)dfrSym("DFRSystemModalShowsCloseBoxWhenFrontMost");
    if (f) f(show ? YES : NO);
}
