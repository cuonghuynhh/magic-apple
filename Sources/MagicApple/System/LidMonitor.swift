import Foundation
import IOKit
import os

// kIOPMMessageClamshellStateChange is a C macro that doesn't import into
// Swift: iokit_family_msg(sub_iokit_powermanagement, 0x100)
//   = sys_iokit (0x38 << 26) | err_sub(13) | 0x100  (IOKit/pwr_mgt/IOPM.h)
private let clamshellStateChangeMsg: UInt32 = 0xE0034100
private let clamshellStateBit: UInt = 1 << 0  // kClamshellStateBit

/// Watches the clamshell via IOPMrootDomain interest notifications — no
/// polling. Callbacks are delivered on the main run loop.
final class LidMonitor {
    /// Called with `true` when the lid closes, `false` when it opens.
    var onChange: ((Bool) -> Void)?

    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var root: io_service_t = 0
    private var closed: Bool?
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "fan")

    func start() {
        guard root == 0 else { return }
        root = IOServiceGetMatchingService(kIOMainPortDefault,
                                           IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else {
            logger.warning("lid: IOPMrootDomain not found")
            return
        }
        let port = IONotificationPortCreate(kIOMainPortDefault)
        self.port = port
        // The run loop source is owned by the port — borrowed reference,
        // never retain/release it (IONotificationPortDestroy disposes both).
        if let rlSrc = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), rlSrc, .defaultMode)
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let kr = IOServiceAddInterestNotification(
            port, root, "IOGeneralInterest", { ctx, _, msg, arg in
                guard let ctx, msg == clamshellStateChangeMsg, let arg else { return }
                let closed = (UInt(bitPattern: arg) & clamshellStateBit) != 0
                Unmanaged<LidMonitor>.fromOpaque(ctx).takeUnretainedValue().update(closed)
            }, ctx, &notifier)
        if kr != kIOReturnSuccess {
            logger.warning("lid: interest notification failed (\(kr))")
        }
        if let v = IORegistryEntryCreateCFProperty(
            root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? Bool {
            closed = v
            if v {
                logger.notice("lid: closed")
                onChange?(true)
            }
        }
    }

    func stop() {
        if notifier != 0 { IOObjectRelease(notifier); notifier = 0 }
        if let port { IONotificationPortDestroy(port); self.port = nil }
        if root != 0 { IOObjectRelease(root); root = 0 }
    }

    private func update(_ newClosed: Bool) {
        guard closed != newClosed else { return }
        closed = newClosed
        logger.notice("lid: \(newClosed ? "closed" : "open", privacy: .public)")
        onChange?(newClosed)
    }
}
