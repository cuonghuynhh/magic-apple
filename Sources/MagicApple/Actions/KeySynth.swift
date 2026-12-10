import AppKit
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

// MARK: - media keys (native system HUD)

extension KeySynth {
    #if DEBUG
    static var mediaKeysPosted = 0
    #endif
    private static let keyTypeSoundUp = 0
    private static let keyTypeSoundDown = 1

    /// One media-key press: bare = 1/16 of the range, ⇧⌥ = 1/64. Both show
    /// the genuine macOS volume HUD.
    static func volumeStep(up: Bool, fine: Bool = true) {
        let keyType = up ? keyTypeSoundUp : keyTypeSoundDown
        postMediaKey(keyType: keyType, down: true, fine: fine)
        postMediaKey(keyType: keyType, down: false, fine: fine)
    }

    private static func postMediaKey(keyType: Int, down: Bool, fine: Bool) {
        #if DEBUG
        if down { mediaKeysPosted += 1 }
        #endif
        let state = down ? 0xA : 0xB
        let flagBits = down ? 0xa00 : 0xb00
        var flags = NSEvent.ModifierFlags(rawValue: UInt(flagBits))
        if fine { flags.formUnion([.shift, .option]) }
        guard let ns = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                          modifierFlags: flags, timestamp: 0,
                                          windowNumber: 0, context: nil, subtype: 8,
                                          data1: (keyType << 16) | (state << 8), data2: -1) else { return }
        ns.cgEvent?.post(tap: .cghidEventTap)
    }
}
