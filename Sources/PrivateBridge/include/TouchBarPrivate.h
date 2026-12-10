#ifndef TOUCH_BAR_PRIVATE_H
#define TOUCH_BAR_PRIVATE_H

#import <AppKit/AppKit.h>

bool PBTouchBarAvailable(void);
bool PBDFRSymbolsResolved(void);
void PBPresentSystemModal(NSTouchBar *bar, NSString *trayIdentifier, int placement);
void PBMinimizeSystemModal(NSTouchBar *bar);
void PBDismissSystemModal(NSTouchBar *bar);
void PBAddSystemTrayItem(NSTouchBarItem *item);
void PBSetControlStripPresence(NSString *identifier, bool present);
void PBShowsCloseBoxWhenFrontmost(bool show);

#endif
