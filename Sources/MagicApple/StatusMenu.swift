import AppKit

final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    var warnings: () -> [String] = { [] }
    var gesturesEnabled: () -> Bool = { true }
    var calibrationEnabled: () -> Bool = { true }
    var launchAtLoginEnabled: () -> Bool = { false }
    var onToggleGestures: ((Bool) -> Void)?
    var onShowTouchBar: (() -> Void)?
    var onToggleCalibration: ((Bool) -> Void)?
    var onResetCalibration: (() -> Void)?
    var onToggleLaunchAtLogin: ((Bool) -> Void)?
    var onOpenConfigDir: (() -> Void)?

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
        menu.addItem(check("Mở khi đăng nhập", state: launchAtLoginEnabled(), action: #selector(toggleLogin(_:))))
        menu.addItem(item("Mở thư mục cấu hình", action: #selector(openConfigDir)))
        menu.addItem(.separator())
        menu.addItem(item("Thoát", action: #selector(quit)))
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
}
