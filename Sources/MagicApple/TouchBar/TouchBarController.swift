import AppKit
import IOKit.ps
import MagicCore
import PrivateBridge
import QuartzCore
import os

/// Per-column glow bookkeeping: the level tracker plus the layer we own.
private struct GlowCellState {
    var tracker: GlowTracker
}

/// Layer-backed single-line value for the temperatures widget: a white
/// CATextLayer masks a plain CALayer whose backgroundColor carries the
/// thermal color, so color animation runs in the render server and the
/// text is only re-rasterized when the digits actually change.
/// Touch-Bar item view that reports a tap through `onTap`. Buttons
/// can't be the item's root view (they render empty on the bar), and a
/// covering button hides the content — so the view itself takes touches.
private final class TapView: NSView {
    var onTap: (() -> Void)?
    override func touchesBegan(with event: NSEvent) { onTap?() }
}

private final class ThermalValueView: NSView {
    private let colorLayer = CALayer()
    private let textLayer = CATextLayer()
    private(set) var currentColor = NSColor.white.withAlphaComponent(0.3).cgColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        colorLayer.backgroundColor = currentColor
        colorLayer.actions = ["backgroundColor": NSNull(), "bounds": NSNull(),
                              "position": NSNull()]
        textLayer.contentsScale = 2
        textLayer.alignmentMode = .center
        textLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        textLayer.fontSize = 15
        textLayer.foregroundColor = NSColor.white.cgColor
        textLayer.string = "--"
        // digit changes are instant; only color animates (via explicit add)
        textLayer.actions = ["string": NSNull(), "bounds": NSNull(), "position": NSNull()]
        colorLayer.mask = textLayer
        layer?.addSublayer(colorLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        colorLayer.frame = bounds
        textLayer.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: 20)
        textLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    /// `s` is applied instantly; when the color differs it animates to
    /// `color` through `keyframes` over 1.2 s. A change under 2/255 per
    /// channel is set instantly instead.
    func set(_ s: String, color: CGColor, keyframes: [CGColor]) {
        textLayer.string = s
        guard color != currentColor else { return }
        let old = currentColor
        currentColor = color
        colorLayer.removeAnimation(forKey: "colorShift")
        if Self.tinyDelta(old, color) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            colorLayer.backgroundColor = color
            CATransaction.commit()
            return
        }
        colorLayer.backgroundColor = color
        let anim = CAKeyframeAnimation(keyPath: "backgroundColor")
        anim.values = keyframes
        anim.duration = 1.2
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        colorLayer.add(anim, forKey: "colorShift")
    }

    private static func tinyDelta(_ a: CGColor, _ b: CGColor) -> Bool {
        guard let ca = NSColor(cgColor: a)?.usingColorSpace(.sRGB),
              let cb = NSColor(cgColor: b)?.usingColorSpace(.sRGB) else { return false }
        let e = 2.0 / 255.0
        return abs(ca.redComponent - cb.redComponent) < e
            && abs(ca.greenComponent - cb.greenComponent) < e
            && abs(ca.blueComponent - cb.blueComponent) < e
    }
}

final class TouchBarController: NSObject, NSTouchBarDelegate {
    static let trayIdentifier = "dev.magicapple.MagicApple.tray"
    private static let idDateTime = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.datetime")
    private static let idBattery = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.battery")
    private static let idAirPods = NSTouchBarItem.Identifier("dev.magicapple.MagicApple.airpods")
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
    private let tblog = Logger(subsystem: "dev.magicapple.MagicApple", category: "touchbar")
    private var airPodsCapLabel: NSTextField?
    private var airPodsModeIcon: NSImageView?
    private var airPodsModeIconW: NSLayoutConstraint?
    private var airPodsIcon: NSImageView?
    private var airPodsWidthConstraint: NSLayoutConstraint?
    /// Last requested state — applied when the item is lazily created.
    private var airPodsState: (cap: String, modeIcon: NSImage?, symbol: String, visible: Bool)?
    /// Tap on the AirPods item → cycle listening mode.
    var onAirPodsTap: (() -> Void)?
    /// Content width follows the cap text (9 pt semibold), min the icon.
    private static let airPodsCapFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    /// 2 pt edge + 1 pt divider + 8 pt gap + content + 8 pt gap + 1 pt divider + 2 pt edge.
    private static func airPodsItemWidth(cap: String) -> CGFloat {
        let text = (cap as NSString).size(withAttributes: [.font: airPodsCapFont]).width
        return max(20, text.rounded(.up)) + 22
    }
    /// Fixed item width — the layout must not shift when the mode changes.
    private static let airPodsFixedWidth = airPodsItemWidth(cap: "ADAPTIVE")
    private var dateCapFormat = "EEE dd/MM"
    private var dateValueFormat = "h:mm a"
    private var dockHost: NSView?
    private var dockWidthConstraint: NSLayoutConstraint?
    private var minuteTimer: Timer?
    private var batterySource: CFRunLoopSource?
    private var chargeAlert: String?
    private var iconCache: [String: NSImage] = [:]
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var tempValues: [ThermalValueView] = []
    private var tempCells: [NSView] = []
    private var tempsView: NSView?
    private var glowCells: [GlowCellState] = []
    private var glowLayer: CAGradientLayer?
    private var glowDominant = -1
    private var glowRisePeriod = 0.0
    private var glowAppliedTrend: Trend = .stable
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
            case .airPods: ids.append(Self.idAirPods)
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
        case Self.idAirPods:
            tblog.notice("making airpods item")
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = makeAirPodsView()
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
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let list = info.flatMap { IOPSCopyPowerSourcesList($0)?.takeRetainedValue() as? [CFTypeRef] } ?? []
        var desc: [String: Any]?
        for ps in list {
            guard let d = info.flatMap({ IOPSGetPowerSourceDescription($0, ps)?.takeUnretainedValue() as? [String: Any] }),
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            desc = d
            break
        }

        let onAC = (desc?[kIOPSPowerSourceStateKey] as? String) != kIOPSBatteryPowerValue
            && desc != nil
        let remaining: BatteryText.Remaining
        if onAC {
            remaining = .unlimited
        } else {
            switch IOPSGetTimeRemainingEstimate() {
            case kIOPSTimeRemainingUnlimited: remaining = .unlimited
            case kIOPSTimeRemainingUnknown: remaining = .unknown
            default: remaining = .seconds(Int(IOPSGetTimeRemainingEstimate()))
            }
        }
        batteryCapLabel?.stringValue = chargeAlert ?? BatteryText.label(remaining)
        batteryLabel?.stringValue = "\(percent(desc: desc))%"
        batteryCapLabel?.textColor = chargeAlert != nil ? .systemOrange
            : .white.withAlphaComponent(0.6)
        batteryLabel?.textColor = chargeAlert != nil ? .systemOrange : .white
    }

    /// While a charge problem is confirmed the battery cap shows the alert
    /// (e.g. `5V ⚠︎`, `−12W`) and both lines go orange. nil restores it.
    func setChargeAlert(_ cap: String?) {
        if cap != chargeAlert {
            chargeAlert = cap
            updateBattery()
        }
    }

    private func percent(desc: [String: Any]?) -> Int {
        guard let d = desc,
              let cur = d[kIOPSCurrentCapacityKey] as? Int,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { return 0 }
        return cur * 100 / max
    }

    // MARK: - AirPods

    /// [divider | cap + symbol | divider]. One button: tap cycles the
    /// listening mode. Collapses to zero width when no capable device is
    /// connected — the bar keeps its item list, only the width toggles.
    private func makeAirPodsView() -> NSView {
        let btn = TapView()
        btn.onTap = { [weak self] in self?.onAirPodsTap?() }
        let cap = NSTextField(labelWithString: "")
        cap.font = Self.airPodsCapFont
        cap.textColor = NSColor.white.withAlphaComponent(0.6)
        cap.alignment = .center
        let modeIcon = NSImageView()
        modeIcon.imageScaling = .scaleProportionallyUpOrDown
        modeIcon.isHidden = true
        let icon = NSImageView()
        icon.contentTintColor = .white
        let dividerL = NSView()
        let dividerR = NSView()
        for d in [dividerL, dividerR] {
            d.wantsLayer = true
            d.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
        }
        for v in [dividerL, cap, modeIcon, icon, dividerR] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(v)
        }
        NSLayoutConstraint.activate([
            dividerL.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 2),
            dividerL.widthAnchor.constraint(equalToConstant: 1),
            dividerL.heightAnchor.constraint(equalToConstant: 22),
            dividerL.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
            cap.topAnchor.constraint(equalTo: btn.topAnchor, constant: 1),
            cap.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            cap.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            modeIcon.topAnchor.constraint(equalTo: btn.topAnchor, constant: 1),
            modeIcon.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            modeIcon.heightAnchor.constraint(equalToConstant: 11),
            icon.topAnchor.constraint(equalTo: cap.bottomAnchor, constant: -1),
            icon.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            dividerR.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -2),
            dividerR.widthAnchor.constraint(equalToConstant: 1),
            dividerR.heightAnchor.constraint(equalToConstant: 22),
            dividerR.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
        ])
        let mw = modeIcon.widthAnchor.constraint(equalToConstant: 20)
        mw.isActive = true
        airPodsModeIconW = mw
        airPodsCapLabel = cap
        airPodsModeIcon = modeIcon
        airPodsIcon = icon
        let w = btn.widthAnchor.constraint(equalToConstant: 0)
        w.isActive = true
        airPodsWidthConstraint = w
        if let st = airPodsState {
            applyModeIcon(st.modeIcon, cap: st.cap, to: cap)
            if st.visible {
                let img = NSImage(systemSymbolName: st.symbol, accessibilityDescription: "AirPods")
                let conf = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
                    .applying(.init(paletteColors: [.white]))
                icon.image = img?.withSymbolConfiguration(conf) ?? img
            }
            w.constant = st.visible ? Self.airPodsFixedWidth : 0
        }
        return btn
    }

    /// Cap row shows the mode icon when `modeIcon` is non-nil, else the
    /// cap text (OFF / … / English fallback). Aspect preserved, ~11 pt tall.
    private func applyModeIcon(_ img: NSImage?, cap: String, to label: NSTextField) {
        if let img {
            airPodsModeIcon?.image = img
            let aspect = img.size.width / max(img.size.height, 1)
            airPodsModeIconW?.constant = (11 * aspect).rounded(.up)
            airPodsModeIcon?.isHidden = false
            label.isHidden = true
        } else {
            airPodsModeIcon?.isHidden = true
            label.isHidden = false
            label.stringValue = cap
        }
    }

    /// Updates the item. `visible` toggles the zero-width collapse; `cap`
    /// is the fallback text, `modeIcon` an already-tinted image or nil,
    /// `symbolName` the device SF Symbol (already resolved).
    func setAirPods(cap: String, modeIcon: NSImage?, symbolName: String, visible: Bool) {
        airPodsState = (cap, modeIcon, symbolName, visible)
        tblog.notice("setAirPods cap=\(cap, privacy: .public) sym=\(symbolName, privacy: .public) visible=\(visible) item=\(self.airPodsCapLabel != nil)")
        if let label = airPodsCapLabel { applyModeIcon(modeIcon, cap: cap, to: label) }
        if visible {
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AirPods")
            let conf = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
                .applying(.init(paletteColors: [.white]))
            airPodsIcon?.image = img?.withSymbolConfiguration(conf) ?? img
        }
        airPodsWidthConstraint?.constant =
            visible ? Self.airPodsFixedWidth : 0
        updateDock() // shrink/restore the dock so the bar always fits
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
        observers.append(nc.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.applyGlowTrend()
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
        // n + 0.5 icons: 4 pt leading inset + n full slots (24 pt icon + 8 pt spacing) + half of the next icon.
        // When the AirPods item is visible it takes the room of whole slots.
        let slots = (airPodsState?.visible == true)
            ? AirPodsDockLayout.slots(airPodsWidth: Double(Self.airPodsFixedWidth))
            : AirPodsDockLayout.fullSlots
        let maxWidth: CGFloat = 4 + CGFloat(Int(slots)) * 32 + 12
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
        tempValues = []
        tempCells = []
        glowCells = (0..<3).map { GlowCellState(tracker: GlowTracker(
            attention: $0 == 2 ? 36 : 90, alert: $0 == 2 ? 40 : 100)) }
        lastTemps = [-1, -1, -1]
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.wantsLayer = true
        row.layer?.masksToBounds = false
        row.edgeInsets = NSEdgeInsets(top: 0, left: 40, bottom: 0, right: 40)
        for name in ["CPU°C", "GPU°C", "BAT°C"] {
            let cap = NSTextField(labelWithString: name)
            cap.font = NSFont.systemFont(ofSize: 9, weight: .semibold)
            cap.textColor = NSColor.white.withAlphaComponent(0.6)
            cap.alignment = .center
            let val = ThermalValueView()
            val.widthAnchor.constraint(equalToConstant: 36).isActive = true
            val.heightAnchor.constraint(equalToConstant: 19).isActive = true
            let col = NSStackView(views: [cap, val])
            col.orientation = .vertical
            col.spacing = 0
            col.alignment = .centerX
            col.widthAnchor.constraint(equalToConstant: 36).isActive = true
            tempValues.append(val)
            tempCells.append(col)
            row.addArrangedSubview(col)
        }
        tempsView = row
        return row
    }

    var demoOverride = false

    func updateTempsTimer() {
        let want = tbPresented && screenAwake && !demoOverride && tempValues.count == 3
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
            stopGlowMotion()
        }
    }

    func applyTemps(_ r: PBTemps) {
        if !tempsDescLogged {
            tempsDescLogged = true
            NSLog("temps: %s (pass %.2f ms)", PBSensorsDescription(), r.passMs)
        }
        let now = CACurrentMediaTime()
        let temps: [Double?] = [
            r.valid & 1 != 0 ? Double(r.cpu) : nil,
            r.valid & 2 != 0 ? Double(r.gpu) : nil,
            r.valid & 4 != 0 ? Double(r.battery) : nil]
        for i in 0..<3 {
            let isBattery = i == 2
            if let t = temps[i] { glowCells[i].tracker.sample(t, at: now) }
            let intVal = temps[i].map { Int($0.rounded()) }
            if intVal != lastTemps[i] {
                let old = lastTemps[i]
                lastTemps[i] = intVal ?? -1
                if let v = intVal, let t = temps[i] {
                    let rgb = isBattery ? ThermalPalette.batteryP3(t) : ThermalPalette.chipP3(t)
                    let color = Self.p3Color(rgb)
                    let kf = old >= 0
                        ? ThermalPalette.keyframesP3(from: Double(old), to: t, battery: isBattery)
                            .map { Self.p3Color($0) }
                        : [color]
                    tempValues[i].set("\(v)°", color: color, keyframes: kf)
                } else {
                    tempValues[i].set("--", color: NSColor.white.withAlphaComponent(0.3).cgColor,
                                      keyframes: [])
                }
            }
        }
        updateGlow(levels: (0..<3).map { temps[$0] == nil ? .none : glowCells[$0].tracker.level })
    }

    // MARK: - heat glow

    private static let glowAnim = CAMediaTimingFunction(name: .easeInEaseOut)

    /// CGColor in the Touch Bar's native Display P3 space.
    private static func p3Color(_ rgb: RGB, alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                components: [rgb.r, rgb.g, rgb.b, alpha])!
    }

    private static func sameColors(_ a: [CGColor], _ b: [CGColor]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { ($0.components ?? []) == ($1.components ?? []) }
    }

    /// One merged heat glow under the whole temps group. The dominant cell
    /// (highest level, then larger spread, then CPU>GPU>BAT) picks color,
    /// width and trend motion; position is the spread-weighted mean of the
    /// active cells' centers. All changes animate 1.2 s in one transaction.
    private func updateGlow(levels: [GlowLevel]) {
        guard let host = tempsView else { return }
        let active = (0..<3).filter { levels[$0] != .none }
        if active.isEmpty {
            if let layer = glowLayer {
                glowLayer = nil
                glowDominant = -1
                glowAppliedTrend = .stable
                glowRisePeriod = 0
                layer.removeAnimation(forKey: "rise")
                layer.removeAnimation(forKey: "settle")
                CATransaction.begin()
                CATransaction.setAnimationDuration(1.2)
                CATransaction.setAnimationTimingFunction(Self.glowAnim)
                CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
                layer.opacity = 0
                CATransaction.commit()
            }
            return
        }
        host.layoutSubtreeIfNeeded()

        let dom = active.min { a, b in
            let la = levels[a] == .alert ? 2 : 1, lb = levels[b] == .alert ? 2 : 1
            if la != lb { return la > lb }
            let sa = glowCells[a].tracker.spread, sb = glowCells[b].tracker.spread
            if sa != sb { return sa > sb }
            return a < b
        }!
        var wsum = 0.0, xsum = 0.0
        for i in active {
            let w: Double = levels[i] == .alert ? 2 : 1 + glowCells[i].tracker.spread
            wsum += w
            xsum += w * Double(tempCells[i].frame.midX)
        }
        let isBattery = dom == 2
        let (rgb, alpha): (RGB, CGFloat) = {
            switch (isBattery, levels[dom]) {
            case (false, .attention): return (ThermalPalette.glowWarmP3, 0.85)
            case (true, .attention): return (ThermalPalette.glowBatteryWarmP3, 0.80)
            case (_, .alert): return (ThermalPalette.glowHotP3, 0.90)
            default: return (ThermalPalette.glowWarmP3, 0)
            }
        }()
        var width: CGFloat = levels[dom] == .alert
            ? host.bounds.width + 120
            : 140 + 60 * CGFloat(glowCells[dom].tracker.spread)
        if active.count >= 2 {
            let xs = active.map { tempCells[$0].frame.midX }
            width = max(width, (xs.max()! - xs.min()!) + 140)
        }
        // The Touch Bar item clips despite masksToBounds=false — keep the
        // glow's edges inside the view so the gradient always fades out.
        var fx = xsum / wsum - width / 2
        if fx < 0 { fx = 0 }
        if fx + width > host.bounds.width { fx = host.bounds.width - width }
        if fx < 0 { fx = 0; width = host.bounds.width }
        let frame = CGRect(x: fx, y: -36, width: width, height: 72)
        let colors = [Self.p3Color(rgb, alpha: alpha),
                      Self.p3Color(rgb, alpha: alpha * 0.55),
                      CGColor(gray: 0, alpha: 0)]

        let layer: CAGradientLayer
        if let l = glowLayer {
            layer = l
        } else {
            let l = CAGradientLayer()
            l.type = .radial
            l.startPoint = CGPoint(x: 0.5, y: 0.5)
            l.endPoint = CGPoint(x: 1, y: 1)
            l.locations = [0, 0.45, 1]
            l.frame = frame
            l.colors = colors
            l.opacity = 1
            host.layer?.insertSublayer(l, at: 0)
            layer = l
            glowLayer = l
        }
        if layer.frame != frame || !Self.sameColors(layer.colors as? [CGColor] ?? [], colors) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(1.2)
            CATransaction.setAnimationTimingFunction(Self.glowAnim)
            layer.frame = frame
            layer.colors = colors
            CATransaction.commit()
        }
        if dom != glowDominant {
            glowDominant = dom
            glowAppliedTrend = .stable
            glowRisePeriod = 0
            layer.removeAnimation(forKey: "rise")
            layer.removeAnimation(forKey: "settle")
        }
        applyGlowTrend()
    }

    /// Trend motion on the shared glow layer, driven by the dominant cell.
    /// Rising = repeating bottom→top travel with fade; falling = one-shot
    /// settle below; stable = back to rest.
    private func applyGlowTrend() {
        guard let layer = glowLayer, glowDominant >= 0 else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let trend = glowCells[glowDominant].tracker.trend
        if reduce {
            layer.removeAnimation(forKey: "rise")
            layer.removeAnimation(forKey: "settle")
            layer.position.y = 0
            layer.opacity = 1
            glowAppliedTrend = trend
            return
        }
        if case .rising(let rate) = trend, case .rising = glowAppliedTrend {
            let p = GlowTracker.risePeriod(rate: rate)
            guard abs(p - glowRisePeriod) > 0.5 else { return }
            glowRisePeriod = p
            layer.removeAnimation(forKey: "rise")
            startRise(layer, period: p)
            return
        }
        guard trend != glowAppliedTrend else { return }
        glowAppliedTrend = trend
        layer.removeAnimation(forKey: "rise")
        layer.removeAnimation(forKey: "settle")
        switch trend {
        case .rising(let rate):
            let p = GlowTracker.risePeriod(rate: rate)
            glowRisePeriod = p
            startRise(layer, period: p)
        case .falling:
            settle(layer, y: -6, opacity: 0.6, name: CAMediaTimingFunction(name: .easeOut))
        case .stable:
            settle(layer, y: 0, opacity: 1, name: Self.glowAnim)
        }
    }

    private func startRise(_ layer: CAGradientLayer, period: Double) {
        let g = CAAnimationGroup()
        let y = CAKeyframeAnimation(keyPath: "position.y")
        y.values = [0, 8]
        let o = CAKeyframeAnimation(keyPath: "opacity")
        o.values = [1, 0.35]
        g.animations = [y, o]
        g.duration = period
        g.repeatCount = .infinity
        g.timingFunction = Self.glowAnim
        layer.position.y = 8
        layer.opacity = 0.35
        layer.add(g, forKey: "rise")
    }

    private func settle(_ layer: CAGradientLayer, y: CGFloat, opacity: Float,
                        name: CAMediaTimingFunction) {
        let g = CAAnimationGroup()
        let py = CABasicAnimation(keyPath: "position.y")
        py.toValue = y
        let po = CABasicAnimation(keyPath: "opacity")
        po.toValue = opacity
        g.animations = [py, po]
        g.duration = 1.2
        g.timingFunction = name
        layer.position.y = y
        layer.opacity = opacity
        layer.add(g, forKey: "settle")
    }

    /// Bar minimized / screen asleep: drop the running glow animation.
    private func stopGlowMotion() {
        glowLayer?.removeAnimation(forKey: "rise")
        glowLayer?.removeAnimation(forKey: "settle")
    }

    /// For the --touchbar-glow-demo stdout line.
    var glowDebugSummary: String {
        ["cpu", "gpu", "bat"].enumerated().map { i, n in
            let g = glowCells[i].tracker
            return "\(n)=\(g.level) \(g.trend)"
        }.joined(separator: " | ")
    }

    @objc private func activateApp(_ sender: NSButton) {
        let pid = pid_t(sender.tag)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
}
