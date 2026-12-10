#ifndef TOUCH_BAR_PRIVATE_H
#define TOUCH_BAR_PRIVATE_H

#import <AppKit/AppKit.h>

bool PBTouchBarAvailable(void);
void PBPresentSystemModal(NSTouchBar *bar, NSString *trayIdentifier);
void PBMinimizeSystemModal(NSTouchBar *bar);
void PBDismissSystemModal(NSTouchBar *bar);
void PBAddSystemTrayItem(NSTouchBarItem *item);
void PBSetControlStripPresence(NSString *identifier, bool present);
void PBShowsCloseBoxWhenFrontmost(bool show);

#endif
