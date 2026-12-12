import CoreGraphics
import IOKit
import os

/// Resolves an IOHIDEvent sender ID to mouse vs trackpad by finding the
/// sending HID service in the I/O Registry (same approach as Scroll
/// Reverser). Results are cached — sender IDs change on reconnect, and
/// unresolved senders are re-tried after 5 s so a 120 Hz scroll stream
/// can't hammer the registry.
final class ScrollSenderResolver {
    private var cache: [UInt64: Bool] = [:]                 // sender → isTrackpad
    private var negative: [UInt64: CFAbsoluteTime] = [:]
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "eventtap")

    /// nil = sender not found in the registry.
    func isTrackpad(sender: UInt64) -> Bool? {
        if let v = cache[sender] { return v }
        if let t = negative[sender], CFAbsoluteTimeGetCurrent() - t < 5 { return nil }
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender))
        guard entry != 0 else {
            negative[sender] = CFAbsoluteTimeGetCurrent()
            return nil
        }
        defer { IOObjectRelease(entry) }
        let product = stringProp(entry, "Product") ?? "?"
        let transport = stringProp(entry, "Transport") ?? "?"
        let accel = stringPropUp(entry, "HIDScrollAccelerationType")
        let trackpad = accel == "HIDTrackpadScrollAcceleration"
            || conformsUp(entry, "AppleMultitouchTrackpadHIDEventDriver")
        cache[sender] = trackpad
        logger.notice("scroll source: sender=0x\(sender, format: .hex) product=\(product, privacy: .public) transport=\(transport, privacy: .public) accel=\(accel ?? "-", privacy: .public) → \(trackpad ? "trackpad" : "mouse", privacy: .public)")
        return trackpad
    }

    private func stringProp(_ entry: io_registry_entry_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    /// Property on the service or any parent (HIDScrollAccelerationType is
    /// published by the event driver, which may sit above the service).
    private func stringPropUp(_ entry: io_registry_entry_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault,
                                        IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))?
            .takeRetainedValue() as? String
    }

    private func conformsUp(_ entry: io_registry_entry_t, _ className: String) -> Bool {
        var e = entry
        defer { if e != entry { IOObjectRelease(e) } }
        for _ in 0..<10 {
            if IOObjectConformsTo(e, className) != 0 { return true }
            var parent = io_registry_entry_t(0)
            guard IORegistryEntryGetParentEntry(e, kIOServicePlane, &parent) == KERN_SUCCESS,
                  parent != 0 else { return false }
            if e != entry { IOObjectRelease(e) }
            e = parent
        }
        return false
    }
}
