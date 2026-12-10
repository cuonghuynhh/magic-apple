import AppKit

final class VolumeHUD {
    private var panel: NSPanel?
    private var bar: NSView?
    private var icon: NSImageView?
    private var hideTimer: Timer?

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 36),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true

        let bg = NSView(frame: p.contentView!.bounds)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        p.contentView?.addSubview(bg)

        let icon = NSImageView(frame: NSRect(x: 10, y: 8, width: 20, height: 20))
        icon.contentTintColor = .white
        bg.addSubview(icon)
        self.icon = icon

        let track = NSView(frame: NSRect(x: 38, y: 14, width: 150, height: 8))
        track.wantsLayer = true
        track.layer?.cornerRadius = 4
        track.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
        bg.addSubview(track)

        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 0, height: 8))
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 4
        bar.layer?.backgroundColor = NSColor.white.cgColor
        track.addSubview(bar)
        self.bar = bar
        return p
    }

    func dumpPNG(_ url: URL) {
        guard let v = panel?.contentView else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    func show(level: Double?) {
        let p = panel ?? makePanel()
        panel = p
        icon?.image = NSImage(systemSymbolName: level == nil ? "speaker.slash.fill" : "speaker.wave.3.fill",
                              accessibilityDescription: nil)
        bar?.frame.size.width = CGFloat(150 * (level ?? 0))

        let cursor = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) } ?? NSScreen.main
        if let f = screen?.frame {
            p.setFrameOrigin(NSPoint(x: f.midX - 100, y: f.minY + 90))
        }
        p.alphaValue = 1
        p.orderFront(nil)
        hideTimer?.invalidate()
    }

    func scheduleHide(after: TimeInterval = 1.0) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: after, repeats: false) { [weak self] _ in
            guard let p = self?.panel else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                p.animator().alphaValue = 0
            } completionHandler: {
                p.orderOut(nil)
            }
        }
    }
}
