import AppKit
import Carbon.HIToolbox
import MagicCore

/// "Phím tắt AirPods" — five rows of shortcut recorders (cycle + one per
/// listening mode). Records the next keyDown through a local event
/// monitor: Esc cancels, Delete/Backspace clears, a combo without a
/// modifier (non-F key) is rejected with an inline hint. A combo already
/// used by another row is moved (the other row is cleared).
final class AirPodsShortcutsWindow: NSPanel, NSWindowDelegate {
    enum Row: Int, CaseIterable {
        case cycle, off, noiseCancellation, transparency, adaptive
        var label: String {
            switch self {
            case .cycle: return "Chuyển chế độ kế tiếp"
            case .off: return "Tắt"
            case .noiseCancellation: return "Chống ồn"
            case .transparency: return "Xuyên âm"
            case .adaptive: return "Thích ứng"
            }
        }
    }

    /// Called with the updated hotkeys after every accepted change.
    var onSave: ((AirPodsHotkeys) -> Void)?
    /// Suspend/resume Carbon registration while recording.
    var onSuspend: ((Bool) -> Void)?
    /// Slot conflicts from the last (re)registration attempt.
    var conflicts: [HotkeyService.Slot: String] = [:] {
        didSet { refreshRows() }
    }

    private var hotkeys: AirPodsHotkeys
    private var buttons: [Row: NSButton] = [:]
    private var hints: [Row: NSTextField] = [:]
    private var recording: Row?
    private var monitor: Any?

    init(hotkeys: AirPodsHotkeys) {
        self.hotkeys = hotkeys
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 240),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Phím tắt AirPods"
        isFloatingPanel = true
        delegate = self
        build()
    }

    private func build() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for row in Row.allCases {
            let label = NSTextField(labelWithString: row.label)
            label.font = .systemFont(ofSize: 13)
            let btn = NSButton(title: "", target: self, action: #selector(record(_:)))
            btn.bezelStyle = .rounded
            btn.tag = row.rawValue
            btn.widthAnchor.constraint(equalToConstant: 150).isActive = true
            buttons[row] = btn
            let hint = NSTextField(labelWithString: "")
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .systemRed
            hint.isHidden = true
            hints[row] = hint
            let line = NSStackView(views: [label, btn])
            line.orientation = .horizontal
            line.spacing = 12
            line.alignment = .centerY
            label.widthAnchor.constraint(equalToConstant: 170).isActive = true
            let cell = NSStackView(views: [line, hint])
            cell.orientation = .vertical
            cell.alignment = .leading
            cell.spacing = 2
            stack.addArrangedSubview(cell)
        }
        contentView = stack
    }

    private func refreshRows() {
        for row in Row.allCases {
            buttons[row]?.title = shortcut(for: row)?.display ?? "Chưa đặt"
            if let msg = conflicts[Self.slot(for: row)] {
                hints[row]?.stringValue = msg
                hints[row]?.isHidden = false
            } else if recording != row {
                hints[row]?.isHidden = true
            }
        }
    }

    private func show() {
        refreshRows()
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func present() { show() }

    // MARK: - shortcut mapping

    private func shortcut(for row: Row) -> KeyShortcut? {
        switch row {
        case .cycle: return hotkeys.cycle
        case .off: return hotkeys.off
        case .noiseCancellation: return hotkeys.noiseCancellation
        case .transparency: return hotkeys.transparency
        case .adaptive: return hotkeys.adaptive
        }
    }

    private func set(_ sc: KeyShortcut?, for row: Row) {
        switch row {
        case .cycle: hotkeys.cycle = sc
        case .off: hotkeys.off = sc
        case .noiseCancellation: hotkeys.noiseCancellation = sc
        case .transparency: hotkeys.transparency = sc
        case .adaptive: hotkeys.adaptive = sc
        }
    }

    private static func slot(for row: Row) -> HotkeyService.Slot {
        switch row {
        case .cycle: return .cycle
        case .off: return .off
        case .noiseCancellation: return .noiseCancellation
        case .transparency: return .transparency
        case .adaptive: return .adaptive
        }
    }

    // MARK: - recording

    @objc private func record(_ sender: NSButton) {
        guard let row = Row(rawValue: sender.tag) else { return }
        stopRecording()
        recording = row
        sender.title = "Nhấn tổ hợp phím…"
        hints[row]?.isHidden = true
        onSuspend?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.capture(e)
            return nil
        }
    }

    private func capture(_ e: NSEvent) {
        guard let row = recording else { return }
        if e.keyCode == UInt16(kVK_Escape) {                      // cancel
            stopRecording()
            return
        }
        if e.keyCode == UInt16(kVK_Delete) || e.keyCode == UInt16(kVK_ForwardDelete) {
            set(nil, for: row)
            finish(sc: nil, row: row)
            return
        }
        var mods: Set<Modifier> = []
        if e.modifierFlags.contains(.command) { mods.insert(.command) }
        if e.modifierFlags.contains(.option) { mods.insert(.option) }
        if e.modifierFlags.contains(.shift) { mods.insert(.shift) }
        if e.modifierFlags.contains(.control) { mods.insert(.control) }
        let sc = KeyShortcut(keyCode: e.keyCode, modifiers: mods)
        guard sc.isValid else {
            hints[row]?.stringValue = "Cần ít nhất một phím ⌘ ⌥ ⌃ ⇧"
            hints[row]?.isHidden = false
            return                                              // keep recording
        }
        for other in Row.allCases where other != row && shortcut(for: other) == sc {
            set(nil, for: other)                                // move, don't duplicate
        }
        set(sc, for: row)
        finish(sc: sc, row: row)
    }

    private func finish(sc: KeyShortcut?, row: Row) {
        stopRecording()
        onSave?(hotkeys)
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        recording = nil
        onSuspend?(false)
        refreshRows()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
    }
}
