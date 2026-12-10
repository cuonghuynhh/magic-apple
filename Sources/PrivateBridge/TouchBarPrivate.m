#import "TouchBarPrivate.h"
#import <objc/message.h>
#import <dlfcn.h>

static void *dfrSym(const char *name) {
    static void *dfr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation",
                     RTLD_NOW | RTLD_GLOBAL);
    });
    return dfr ? dlsym(dfr, name) : NULL;
}

bool PBDFRSymbolsResolved(void) {
    return dfrSym("DFRSystemModalShowsCloseBoxWhenFrontMost") != NULL &&
           dfrSym("DFRElementSetControlStripPresenceForIdentifier") != NULL;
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

void PBPresentSystemModal(NSTouchBar *bar, NSString *trayIdentifier, int placement) {
    Class tb = NSClassFromString(@"NSTouchBar");
    if (placement == -2) {
        callClassVoidII(tb, NSSelectorFromString(@"presentSystemModalFunctionBar:systemTrayItemIdentifier:"),
                        bar, trayIdentifier);
        return;
    }
    if (placement >= 0) {
        SEL sel = NSSelectorFromString(@"presentSystemModalTouchBar:placement:systemTrayItemIdentifier:");
        if ([tb respondsToSelector:sel]) {
            ((void (*)(id, SEL, id, CGFloat, id))objc_msgSend)(tb, sel, bar, (CGFloat)placement, trayIdentifier);
            return;
        }
    }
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
