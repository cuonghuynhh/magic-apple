import AppKit
import MagicCore
import os

/// Resolves listening-mode icons from listening-mode-icons.json (bundled,
/// with an optional user override in Application Support). Every source
/// can fail to load — resolution falls through to the next, and the
/// caller falls back to the English cap text when all fail.
final class ModeIcons {
    private let table: ModeIconTable
    /// resolved once per (productID, mode); nil img = render cap text
    private struct CacheEntry { let img: NSImage? }
    private var cache: [Int: [ListeningMode: CacheEntry]] = [:]
    private let log = Logger(subsystem: "dev.magicapple.MagicApple", category: "airpods")
    /// Same tint as the cap labels (white α0.6) so icons read as text.
    private let tint = NSColor.white.withAlphaComponent(0.6)

    init() {
        let bundleData = Bundle.main.url(forResource: "listening-mode-icons", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
        let userData = FileManager.default.contents(
            atPath: NSHomeDirectory() + "/Library/Application Support/MagicApple/listening-mode-icons.json")
        table = ModeIconTable(bundle: bundleData, user: userData)
    }

    /// Tinted icon for the mode, or nil (caller shows the cap text).
    func image(productID: Int, mode: ListeningMode) -> NSImage? {
        if let cached = cache[productID]?[mode] { return cached.img }
        var img: NSImage?
        var source = "none"
        for src in table.sources(productID: productID, mode: mode) {
            if let loaded = load(src) {
                img = loaded
                source = src.desc
                break
            }
            if case .text = src { source = src.desc; break } // terminal: use the cap text
        }
        if cache[productID] == nil { cache[productID] = [:] }
        cache[productID]![mode] = CacheEntry(img: img)
        let msg = "mode icon pid=0x\(String(productID, radix: 16)) \(mode.modeKey) source=\(source)"
        log.notice("\(msg, privacy: .public)")
        return img
    }

    private func load(_ src: ModeIconSource) -> NSImage? {
        switch src {
        case .asset(let fw, let name):
            guard let img = Bundle(
                path: "/System/Library/PrivateFrameworks/\(fw).framework"
            )?.image(forResource: name) else { return nil }
            return tinted(img)
        case .privateSymbol(let name):
            let sel = NSSelectorFromString("imageWithPrivateSystemSymbolName:")
            guard NSImage.responds(to: sel),
                  let img = (NSImage.self as AnyObject)
                    .perform(sel, with: name)?.takeUnretainedValue() as? NSImage
            else { return nil }
            return tinted(img)
        case .symbol(let name):
            guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            else { return nil }
            return tinted(img)
        case .text:
            return nil
        }
    }

    /// Recolors to the cap tint: draw the image then fill its alpha with
    /// the color (works for non-template asset images too).
    private func tinted(_ img: NSImage) -> NSImage {
        NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            self.tint.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }
}
