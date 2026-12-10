import AppKit
import IOKit.ps
import MagicCore
import PrivateBridge

final class TouchBarController: NSObject, NSTouchBarDelegate {
    static let trayIdentifier = "dev.magicapple.MagicApple.tray"
    private static let idDateTime = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.datetime")
    private static let idBattery = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.battery")
    private static let idDock = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.dock")
    private static let idTemps = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.temps")
    private static let idTray = NSTouchBarItem.Identifier(trayIdentifier)
    private static let idEscDummy = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.escdummy")

    private let widgets: [TouchBarWidget]
    private var bar: NSTouchBar?
    private var trayItem: NSCustomTouchBarItem?
    private var dateCapLabel: NSTextField?
    private var dateValueLabel: NSTextField?
    private var batteryCapLabel: NSTextField?
    private var batteryLabel: NSTextField?
    private var dateCapFormat = "EEE dd/MM"
    private var dateValueFormat = "h:mm a"
    private var dockHost: NSView?
    private var dockWidthConstraint: NSLayoutConstraint?
    private var minuteTimer: Timer?
    private var batterySource: CFRunLoopSource?
    private var iconCache: [String: NSImage] = [:]
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var tempLabels: [NSTextField] = []
    private var lastTemps: [Int] = [-1, -1, -1]
    private var tempsTimer: DispatchSourceTimer?
    private var tempsDescLogged = false
    private var screenAwake = true
    private var tbPresented = false
    private lazy var formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    init(widgets: [TouchBarWidget]) {
        self.widgets = widgets
        super.init()
    }

    var available: Bool { PBTouchBarAvailable() }

    func start() {
        guard PBTouchBarAvailable(), !started else { return }
        started = true
        if let spec = widgets.compactMap({ w -> String? in
            if case .dateTime(let f) = w { return f }
            return nil
        }).first {
            let parts = TouchBarDateParts.split(format: spec)
            dateCapFormat = parts.label
            dateValueFormat = parts.value
        }

        let btn = NSButton(image: NSImage(systemSymbolName: "hand.tap",
                                          accessibilityDescription: "MagicApple") ?? NSImage(),
                           target: self, action: #selector(representFromTray))
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        let item = NSCustomTouchBarItem(identifier: Self.idTray)
        item.view = btn
        trayItem = item
        PBAddSystemTrayItem(item)
        startDateTimer()
        startBatterySource()
        watchWorkspace()
    }

    func present() {
        guard PBTouchBarAvailable() else { return }
        start()
        let bar = NSTouchBar()
        bar.delegate = self
        var ids: [NSTouchBarItem.Identifier] = []
        for w in widgets {
            switch w {
            case .dateTime: ids.append(Self.idDateTime)
            case .batteryRemaining: ids.append(Self.idBattery)
            case .dock: ids.append(Self.idDock)
            case .temperatures: ids.append(Self.idTemps)
            }
        }
        bar.defaultItemIdentifiers = ids
        bar.escapeKeyReplacementItemIdentifier = Self.idEscDummy
        self.bar = bar
        PBShowsCloseBoxWhenFrontmost(false)
        PBPresentSystemModal(bar, Self.trayIdentifier, -1)
        PBSetControlStripPresence(Self.trayIdentifier, true)
        tbPresented = true
        updateTempsTimer()
    }

    func minimize() {
        guard let bar else { return }
        tbPresented = false
        updateTempsTimer()
        PBMinimizeSystemModal(bar)
    }

    @objc private func representFromTray() {
        present()
    }

    func refreshAfterWake() {
        updateDate()
        updateBattery()
        updateDock()
    }

    // MARK: - NSTouchBarDelegate

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch identifier {
        case Self.idDateTime:
            let (col, cap, val) = Self.column("", "", width: 70)
            dateCapLabel = cap
            dateValueLabel = val
            updateDate()
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = col
            return item
        case Self.idBattery:
            let (col, cap, val) = Self.column("", "", width: 44)
            batteryCapLabel = cap
            batteryLabel = val
            updateBattery()
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = col
            return item
        case Self.idDock:
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.horizontalScrollElasticity = .allowed
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = scroll
            dockHost = scroll
            updateDock()
            return item
        case Self.idTemps:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = makeTempsView()
            return item
        case Self.idEscDummy:
            let v = NSView(frame: .zero)
            v.widthAnchor.constraint(equalToConstant: 0).isActive = true
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            return item
        default:
            return nil
        }
    }

    // MARK: - date/time

    private func startDateTimer() {
        updateDate()
        let now = Date()
        let nextMinute = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60 + 60)
        let timer = Timer(fire: nextMinute, interval: 60, repeats: true) { [weak self] _ in self?.updateDate() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
        observers.append(NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
                self?.updateDate()
            })
    }

    private func updateDate() {
        formatter.dateFormat = dateCapFormat
        dateCapLabel?.stringValue = formatter.string(from: Date()).uppercased()
        formatter.dateFormat = dateValueFormat
        dateValueLabel?.stringValue = formatter.string(from: Date())
    }

    // MARK: - battery

    private func startBatterySource() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        batterySource = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<TouchBarController>.fromOpaque(ctx).takeUnretainedValue().updateBattery()
        }, ctx)?.takeRetainedValue()
        if let s = batterySource {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .defaultMode)
        }
    }

    private func updateBattery() {
        let secs = IOPSGetTimeRemainingEstimate()
        let remaining: BatteryText.Remaining
        switch secs {
        case kIOPSTimeRemainingUnlimited: remaining = .unlimited
        case kIOPSTimeRemainingUnknown: remaining = .unknown
        default: remaining = .seconds(Int(secs))
        }
        batteryCapLabel?.stringValue = BatteryText.label(remaining)
        batteryLabel?.stringValue = "\(batteryPercent())%"
    }

    private func batteryPercent() -> Int {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return 0 }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return cur * 100 / max
        }
        return 0
    }

    // MARK: - dock

    private func watchWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                        object: nil, queue: .main) { [weak self] _ in self?.updateDock() })
        observers.append(nc.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            self?.screenAwake = false
            self?.updateTempsTimer()
        })
        observers.append(nc.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            self?.screenAwake = true
            self?.updateTempsTimer()
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                        object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.iconCache.removeValue(forKey: app.bundleIdentifier ?? "pid-\(app.processIdentifier)")
            }
            self?.updateDock()
        })
    }

    private func icon(for app: NSRunningApplication) -> NSImage? {
        let key = app.bundleIdentifier ?? "pid-\(app.processIdentifier)"
        if let cached = iconCache[key] { return cached }
        guard let src = app.icon else { return nil }
        let img = NSImage(size: NSSize(width: 24, height: 24))
        img.lockFocus()
        src.draw(in: NSRect(x: 0, y: 0, width: 24, height: 24),
                 from: NSRect(origin: .zero, size: src.size), operation: .sourceOver, fraction: 1)
        img.unlockFocus()
        iconCache[key] = img
        return img
    }

    private func updateDock() {
        guard let scroll = dockHost as? NSScrollView else { return }
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 1, left: 4, bottom: 1, right: 4)
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let btn = NSButton(image: icon(for: app) ?? NSImage(), target: self, action: #selector(activateApp(_:)))
            btn.isBordered = false
            btn.setButtonType(.momentaryChange)
            btn.tag = Int(app.processIdentifier)
            btn.widthAnchor.constraint(equalToConstant: 24).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 24).isActive = true

            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor.white.cgColor
            dot.layer?.cornerRadius = 1.5
            dot.widthAnchor.constraint(equalToConstant: 3).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 3).isActive = true

            let col = NSStackView(views: [btn, dot])
            col.orientation = .vertical
            col.spacing = 1
            col.alignment = .centerX
            stack.addArrangedSubview(col)
        }
        let doc = NSView()
        doc.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        let size = stack.fittingSize
        doc.frame = NSRect(origin: .zero, size: size)
        // 9.5 icons: 4 pt leading inset + 9 full slots (24 pt icon + 8 pt spacing) + half of the 10th icon
        let maxWidth: CGFloat = 4 + 9 * 32 + 12
        if let c = dockWidthConstraint {
            c.constant = min(size.width, maxWidth)
        } else {
            let c = scroll.widthAnchor.constraint(equalToConstant: min(size.width, maxWidth))
            c.isActive = true
            dockWidthConstraint = c
        }
        scroll.documentView = doc
    }

    // MARK: - temperatures

    /// Shared two-line column style: 9 pt semibold dimmed cap label over a
    /// 15 pt semibold monospaced value.
    private static func column(_ capText: String, _ valueText: String,
                               width: CGFloat) -> (NSStackView, NSTextField, NSTextField) {
        let cap = NSTextField(labelWithString: capText)
        cap.font = NSFont.systemFont(ofSize: 9, weight: .semibold)
        cap.textColor = NSColor.white.withAlphaComponent(0.6)
        cap.alignment = .center
        let val = NSTextField(labelWithString: valueText)
        val.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        val.textColor = .white
        val.alignment = .center
        let col = NSStackView(views: [cap, val])
        col.orientation = .vertical
        col.spacing = 0
        col.alignment = .centerX
        col.widthAnchor.constraint(equalToConstant: width).isActive = true
        return (col, cap, val)
    }

    private func makeTempsView() -> NSView {
        tempLabels = []
        lastTemps = [-1, -1, -1]
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        for name in ["CPU°C", "GPU°C", "BAT°C"] {
            let (col, _, val) = Self.column(name, "--", width: 36)
            tempLabels.append(val)
            row.addArrangedSubview(col)
        }
        return row
    }

    private func updateTempsTimer() {
        let want = tbPresented && screenAwake && tempLabels.count == 3
        if want, tempsTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "dev.magicapple.MagicApple.temps", qos: .utility))
            t.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in
                let r = TempsProvider.shared.current()
                DispatchQueue.main.async { self?.applyTemps(r) }
            }
            tempsTimer = t
            t.resume()
        } else if !want, let t = tempsTimer {
            tempsTimer = nil
            t.cancel()
        }
    }

    private func applyTemps(_ r: PBTemps) {
        if !tempsDescLogged {
            tempsDescLogged = true
            NSLog("temps: %s (pass %.2f ms)", PBSensorsDescription(), r.passMs)
        }
        let vals = [r.valid & 1 != 0 ? Int(r.cpu.rounded()) : nil,
                    r.valid & 2 != 0 ? Int(r.gpu.rounded()) : nil,
                    r.valid & 4 != 0 ? Int(r.battery.rounded()) : nil]
        for i in 0..<3 {
            let v = vals[i]
            if v == lastTemps[i] { continue }
            lastTemps[i] = v ?? -1
            tempLabels[i].stringValue = v.map { "\($0)°" } ?? "--"
        }
    }

    @objc private func activateApp(_ sender: NSButton) {
        let pid = pid_t(sender.tag)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
}
