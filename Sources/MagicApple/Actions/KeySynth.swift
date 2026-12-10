import CoreGraphics
import MagicCore

enum KeySynth {
    private static var held: Set<Modifier> = []

    private static func flags(_ mods: Set<Modifier>) -> CGEventFlags {
        var f = CGEventFlags()
        if mods.contains(.command) { f.insert(.maskCommand) }
        if mods.contains(.option) { f.insert(.maskAlternate) }
        if mods.contains(.control) { f.insert(.maskControl) }
        if mods.contains(.shift) { f.insert(.maskShift) }
        return f
    }

    private static func flag(_ m: Modifier) -> CGEventFlags {
        switch m {
        case .command: .maskCommand
        case .option: .maskAlternate
        case .control: .maskControl
        case .shift: .maskShift
        }
    }

    private static func keyCode(_ m: Modifier) -> CGKeyCode {
        switch m {
        case .command: 55
        case .option: 58
        case .control: 59
        case .shift: 56
        }
    }

    static func press(_ s: KeyShortcut) {
        var f = flags(s.modifiers)
        if (123...126).contains(Int(s.keyCode)) { f.formUnion([.maskSecondaryFn, .maskNumericPad]) }
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(s.keyCode), keyDown: true) {
            down.flags = f
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(s.keyCode), keyDown: false) {
            up.flags = f
            up.post(tap: .cghidEventTap)
        }
    }

    static func holdModifier(_ m: Modifier) {
        guard !held.contains(m) else { return }
        held.insert(m)
        let src = CGEventSource(stateID: .hidSystemState)
        if let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode(m), keyDown: true) {
            e.flags = flags(held)
            e.post(tap: .cghidEventTap)
        }
    }

    static func releaseAllHeld() {
        let src = CGEventSource(stateID: .hidSystemState)
        for m in held {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode(m), keyDown: false) {
                e.post(tap: .cghidEventTap)
            }
        }
        held.removeAll()
        if let e = CGEvent(source: src) {
            e.type = .flagsChanged
            e.flags = []
            e.post(tap: .cghidEventTap)
        }
    }

    static func middleClick() {
        let pos = CGEvent(source: nil)?.location ?? .zero
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .otherMouseDown, mouseCursorPosition: pos, mouseButton: .center)?
            .post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: src, mouseType: .otherMouseUp, mouseCursorPosition: pos, mouseButton: .center)?
            .post(tap: .cghidEventTap)
    }

    static func tabKey(backwards: Bool) {
        var f = flags(held)
        if backwards { f.insert(.maskShift) }
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: 48, keyDown: true) {
            down.flags = f
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: src, virtualKey: 48, keyDown: false) {
            up.flags = f
            up.post(tap: .cghidEventTap)
        }
    }
}
