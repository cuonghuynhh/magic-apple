import AppKit
import MagicCore

final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    var warnings: () -> [String] = { [] }
    var chargeLines: () -> [String] = { [] }
    var memoryLines: () -> [String] = { [] }
    var onMenuOpenChanged: ((Bool) -> Void)?
    var onShowMemory: (() -> Void)?
    private var headerItems: [NSMenuItem] = []
    private var shownSymbol = "hand.tap"
    private var menuOpen = false
    private var showMemoryItem: NSMenuItem?
    enum AlertSource { case charge, memory }
    private var alertSources: Set<AlertSource> = []
    var gesturesEnabled: () -> Bool = { true }
    var calibrationEnabled: () -> Bool = { true }
    var launchAtLoginEnabled: () -> Bool = { false }
    var onToggleGestures: ((Bool) -> Void)?
    var onShowTouchBar: (() -> Void)?
    var onToggleCalibration: ((Bool) -> Void)?
    var onResetCalibration: (() -> Void)?
    var onToggleLaunchAtLogin: ((Bool) -> Void)?
    var onOpenConfigDir: (() -> Void)?
    var fanStatus: () -> String = { "" }
    var fanMode: () -> FanMode = { .apple }
    var helperInstalled: () -> Bool = { false }
    var helperReachable: () -> Bool = { false }
    var helperVersionText: () -> String = { "" }
    var helperMismatch: () -> Bool = { false }
    var scrollInvertVertical: () -> Bool = { false }
    var scrollInvertHorizontal: () -> Bool = { false }
    var onToggleScrollInvertVertical: ((Bool) -> Void)?
    var onToggleScrollInvertHorizontal: ((Bool) -> Void)?
    var onSetFanMode: ((FanMode) -> Void)?
    var onInstallHelper: (() -> Void)?
    var onUninstallHelper: (() -> Void)?
    var airPodsDevices: () -> [AirPodsService.Device] = { [] }
    var airPodsHotkeys: () -> AirPodsHotkeys = { AirPodsHotkeys() }
    var onAirPodsMode: ((String, ListeningMode) -> Void)?
    var onAirPodsShortcuts: (() -> Void)?

    override init() {
        super.init()
        item.button?.image = NSImage(systemSymbolName: "hand.tap",
                                     accessibilityDescription: "MagicApple")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }
}

extension StatusMenu: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        headerItems = []
        for l in chargeLines() + memoryLines() {
            let m = NSMenuItem(title: l, action: nil, keyEquivalent: "")
            m.isEnabled = false
            menu.addItem(m)
            headerItems.append(m)
        }
        showMemoryItem = memoryLines().isEmpty ? nil
            : item("Chi tiết bộ nhớ…", action: #selector(openMemory))
        if let sm = showMemoryItem { menu.addItem(sm) }
        if !headerItems.isEmpty { menu.addItem(.separator()) }

        for w in warnings() {
            let m = NSMenuItem(title: w, action: nil, keyEquivalent: "")
            m.isEnabled = false
            menu.addItem(m)
        }
        if !warnings().isEmpty { menu.addItem(.separator()) }

        menu.addItem(check("Bật cử chỉ", state: gesturesEnabled(), action: #selector(toggleGestures(_:))))
        menu.addItem(item("Hiện Touch Bar", action: #selector(showTouchBar)))
        menu.addItem(check("Tự hiệu chỉnh", state: calibrationEnabled(), action: #selector(toggleCalibration(_:))))
        menu.addItem(item("Reset calibration", action: #selector(resetCalibration)))
        menu.addItem(.separator())
        let fan = item("Quạt", action: #selector(noop(_:)))
        fan.submenu = fanMenu()
        menu.addItem(fan)
        let scroll = item("Cuộn chuột", action: #selector(noop(_:)))
        scroll.submenu = scrollMenu()
        menu.addItem(scroll)
        let aps = airPodsDevices()
        if aps.isEmpty {
            let none = item("Không có AirPods kết nối", action: #selector(noop(_:)))
            none.isEnabled = false
            menu.addItem(none)
            menu.addItem(item("Phím tắt AirPods…", action: #selector(openAirPodsShortcuts)))
        } else {
            for d in aps {
                let dev = item(d.name, action: #selector(noop(_:)))
                dev.submenu = airPodsMenu(d)
                menu.addItem(dev)
            }
        }
        menu.addItem(check("Mở khi đăng nhập", state: launchAtLoginEnabled(), action: #selector(toggleLogin(_:))))
        menu.addItem(item("Mở thư mục cấu hình", action: #selector(openConfigDir)))
        menu.addItem(.separator())
        menu.addItem(item("Thoát", action: #selector(quit)))
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true; onMenuOpenChanged?(true) }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false; onMenuOpenChanged?(false) }

    /// Retitles the charge/memory lines in place while the menu is
    /// tracking — NSMenu redraws changed titles without a rebuild.
    func refreshHeader() {
        // closed menus are rebuilt in menuNeedsUpdate; skip the churn
        guard menuOpen, let menu = item.menu else { return }
        let lines = chargeLines() + memoryLines()
        while headerItems.count < lines.count {
            let m = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            m.isEnabled = false
            menu.insertItem(m, at: headerItems.count)
            headerItems.append(m)
        }
        while headerItems.count > lines.count {
            menu.removeItem(headerItems.removeLast())
        }
        for (i, l) in lines.enumerated() { headerItems[i].title = l }
        if showMemoryItem == nil && !memoryLines().isEmpty {
            let sm = item("Chi tiết bộ nhớ…", action: #selector(openMemory))
            menu.insertItem(sm, at: headerItems.count)
            showMemoryItem = sm
        }
    }

    /// Any alert → orange glyph (charge wins the icon); none → hand.tap.
    func setAlert(_ source: AlertSource, _ on: Bool) {
        if on { alertSources.insert(source) } else { alertSources.remove(source) }
        let symbol = alertSources.contains(.charge) ? "bolt.trianglebadge.exclamationmark"
            : alertSources.isEmpty ? "hand.tap" : "memorychip"
        // reassigning the image redraws the status item in MenuBarAgent —
        // only touch it when the glyph actually changes
        guard symbol != shownSymbol else { return }
        shownSymbol = symbol
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MagicApple")
            ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "MagicApple")
        item.button?.contentTintColor = alertSources.isEmpty ? nil : .systemOrange
    }


    private func item(_ title: String, action: Selector) -> NSMenuItem {
        let m = NSMenuItem(title: title, action: action, keyEquivalent: "")
        m.target = self
        return m
    }

    private func check(_ title: String, state: Bool, action: Selector) -> NSMenuItem {
        let m = item(title, action: action)
        m.state = state ? .on : .off
        return m
    }

    @objc private func toggleGestures(_ sender: NSMenuItem) {
        onToggleGestures?(!gesturesEnabled())
    }
    @objc private func showTouchBar() { onShowTouchBar?() }
    @objc private func toggleCalibration(_ sender: NSMenuItem) {
        onToggleCalibration?(!calibrationEnabled())
    }
    @objc private func resetCalibration() { onResetCalibration?() }
    @objc private func toggleLogin(_ sender: NSMenuItem) {
        onToggleLaunchAtLogin?(!launchAtLoginEnabled())
    }
    @objc private func openConfigDir() { onOpenConfigDir?() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func noop(_ sender: NSMenuItem) {}

    private func fanMenu() -> NSMenu {
        let m = NSMenu()
        let status = NSMenuItem(title: fanStatus(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        m.addItem(status)
        m.addItem(.separator())
        let modes: [(String, FanMode)] = [
            ("Apple (mặc định)", .apple),
            ("Yên lặng", .quiet),
            ("Cân bằng", .balanced),
            ("Mát", .cool),
        ]
        for (title, mode) in modes {
            let i = item(title, action: #selector(pickFanMode(_:)))
            i.representedObject = mode.rawValue
            i.state = mode == fanMode() ? .on : .off
            m.addItem(i)
        }
        m.addItem(.separator())
        if !helperInstalled() {
            m.addItem(item("Cài helper điều khiển quạt…", action: #selector(installHelper)))
        } else if !helperReachable() {
            m.addItem(item("Sửa helper quạt (tin cậy chứng chỉ)…", action: #selector(installHelper)))
            m.addItem(item("Gỡ helper quạt", action: #selector(uninstallHelper)))
        } else {
            let v = helperVersionText()
            let label = helperMismatch()
                ? "Helper quạt \(v.isEmpty ? "" : "v\(v) ")— cài lại…"
                : "Helper quạt: đã cài\(v.isEmpty ? "" : " v\(v)")"
            let i = item(label, action: helperMismatch() ? #selector(installHelper) : #selector(noop(_:)))
            i.isEnabled = helperMismatch()
            m.addItem(i)
            m.addItem(item("Gỡ helper quạt", action: #selector(uninstallHelper)))
        }
        return m
    }

    private func scrollMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(check("Đảo chiều cuộn dọc", state: scrollInvertVertical(),
                        action: #selector(toggleScrollVertical(_:))))
        m.addItem(check("Đảo chiều cuộn ngang", state: scrollInvertHorizontal(),
                        action: #selector(toggleScrollHorizontal(_:))))
        m.addItem(.separator())
        let note = NSMenuItem(title: "Chỉ áp dụng cho chuột — trackpad giữ nguyên",
                              action: nil, keyEquivalent: "")
        note.isEnabled = false
        m.addItem(note)
        return m
    }

    @objc private func toggleScrollVertical(_ sender: NSMenuItem) {
        onToggleScrollInvertVertical?(!scrollInvertVertical())
    }
    @objc private func toggleScrollHorizontal(_ sender: NSMenuItem) {
        onToggleScrollInvertHorizontal?(!scrollInvertHorizontal())
    }

    @objc private func pickFanMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = FanMode(rawValue: raw) else { return }
        onSetFanMode?(mode)
    }
    @objc private func installHelper() { onInstallHelper?() }
    @objc private func uninstallHelper() { onUninstallHelper?() }

    // MARK: - AirPods

    private struct ModeRef {
        let device: String
        let mode: ListeningMode
    }

    private func airPodsMenu(_ d: AirPodsService.Device) -> NSMenu {
        let m = NSMenu()
        let hk = airPodsHotkeys()
        for mode in d.supported {
            var title = mode.title
            let sc: KeyShortcut? = switch mode {
            case .off: hk.off
            case .noiseCancellation: hk.noiseCancellation
            case .transparency: hk.transparency
            case .adaptive: hk.adaptive
            }
            if let sc { title += "  " + sc.display }
            let i = item(title, action: #selector(pickAirPodsMode(_:)))
            i.representedObject = ModeRef(device: d.id, mode: mode)
            i.state = mode == d.mode ? .on : .off
            m.addItem(i)
        }
        m.addItem(.separator())
        m.addItem(item("Phím tắt…", action: #selector(openAirPodsShortcuts)))
        return m
    }

    @objc private func pickAirPodsMode(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? ModeRef else { return }
        onAirPodsMode?(ref.device, ref.mode)
    }
    @objc private func openAirPodsShortcuts() { onAirPodsShortcuts?() }
    @objc private func openMemory() { onShowMemory?() }
}
