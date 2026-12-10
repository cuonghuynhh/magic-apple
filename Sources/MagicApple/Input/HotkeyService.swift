import Carbon
import MagicCore
import os

/// Global hotkeys via Carbon RegisterEventHotKey (no Accessibility
/// needed). Re-register on config change; a failed registration is
/// reported back so the UI can flag the combo as taken by another app.
final class HotkeyService {
    enum Slot: UInt32 {
        case cycle = 1, off, noiseCancellation, transparency, adaptive
    }

    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "hotkey")
    private var refs: [Slot: EventHotKeyRef] = [:]
    /// Slot → error message when RegisterEventHotKey fails.
    private(set) var conflicts: [Slot: String] = [:]
    /// Registered while the shortcut recorder is capturing so the combo
    /// isn't swallowed.
    private(set) var suspended = false
    var onFire: ((Slot) -> Void)?
    var onConflictsChanged: (() -> Void)?

    private static let signature = OSType(0x4D414150)   // 'MAAP'

    func registerAll(_ hk: AirPodsHotkeys) {
        unregisterAll()
        let entries: [(Slot, KeyShortcut?)] = [
            (.cycle, hk.cycle),
            (.off, hk.off),
            (.noiseCancellation, hk.noiseCancellation),
            (.transparency, hk.transparency),
            (.adaptive, hk.adaptive),
        ]
        var newConflicts: [Slot: String] = [:]
        for (slot, sc) in entries {
            guard let sc else { continue }
            var mods: UInt32 = 0
            if sc.modifiers.contains(.command) { mods |= UInt32(cmdKey) }
            if sc.modifiers.contains(.option) { mods |= UInt32(optionKey) }
            if sc.modifiers.contains(.shift) { mods |= UInt32(shiftKey) }
            if sc.modifiers.contains(.control) { mods |= UInt32(controlKey) }
            let hkid = EventHotKeyID(signature: Self.signature, id: slot.rawValue)
            var ref: EventHotKeyRef?
            let err = RegisterEventHotKey(UInt32(sc.keyCode), mods, hkid,
                                          GetApplicationEventTarget(), 0, &ref)
            if err == noErr, let ref {
                refs[slot] = ref
            } else {
                newConflicts[slot] = "Tổ hợp này đang được app khác dùng"
                logger.notice("hotkey \(sc.display, privacy: .public) registration failed: \(err)")
            }
        }
        if newConflicts != conflicts {
            conflicts = newConflicts
            onConflictsChanged?()
        }
        installHandlerOnce()
    }

    func unregisterAll() {
        for (_, ref) in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
    }

    /// Temporarily drop registrations while the shortcut recorder is
    /// capturing the next keyDown.
    func suspend(_ on: Bool, config: AirPodsHotkeys) {
        guard on != suspended else { return }
        suspended = on
        if on { unregisterAll() } else { registerAll(config) }
    }

    // MARK: - event handler

    private var handlerInstalled = false

    private func installHandlerOnce() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), Self.handlerProc, 1,
                            &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    private static let handlerProc: EventHandlerUPP = { _, event, ctx in
        guard let ctx, let event else { return OSStatus(eventNotHandledErr) }
        let me = Unmanaged<HotkeyService>.fromOpaque(ctx).takeUnretainedValue()
        var hk = EventHotKeyID()
        let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &hk)
        guard err == noErr, hk.signature == signature,
              let slot = Slot(rawValue: hk.id) else { return OSStatus(eventNotHandledErr) }
        DispatchQueue.main.async { me.onFire?(slot) }
        return noErr
    }
}
