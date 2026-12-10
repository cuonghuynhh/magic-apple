import AppKit
import QuartzCore
import CoreGraphics
import MagicCore
import os

final class EventTapService {
    private let consumeClick: () -> Trigger?
    private let onClickTrigger: (Trigger) -> Void
    var suppressesSecondaryClick: (() -> Bool)?
    var enabled = true
    private(set) var pointerDelta: (dx: Double, dy: Double) = (0, 0)

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pointerHeld = false
    private var frozenPoint = CGPoint.zero
    private var holdSafety: DispatchWorkItem?
    private var swallowingLeftUp = false
    private var swallowingRightUp = false
    private var pending4: (gate: FourFingerClickGate, trig: Trigger, beganAt: Double, reason: String)?
    private var loggedNoPressure = false
    var clickForce: () -> Double = { 0.5 }
    private lazy var debug = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")?.bool(forKey: "debugGestures") ?? false
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "eventtap")

    init(consumeClick: @escaping () -> Trigger?, onClickTrigger: @escaping (Trigger) -> Void) {
        self.consumeClick = consumeClick
        self.onClickTrigger = onClickTrigger
    }

    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) | (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << 34)   // pressure
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<EventTapService>.fromOpaque(refcon).takeUnretainedValue()
                .handle(type: type, event: event)
        }, userInfo: ctx) else {
            logger.error("CGEvent tap creation failed")
            return false
        }
        tap = port
        runLoopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func stop() {
        if let s = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        runLoopSource = nil
        if let t = tap { CFMachPortInvalidate(t) }
        tap = nil
    }

    func holdPointer() {
        guard !pointerHeld else { return }
        CGAssociateMouseAndMouseCursorPosition(0)
        frozenPoint = CGEvent(source: nil)?.location ?? NSEvent.mouseLocation
        pointerDelta = (0, 0)
        pointerHeld = true
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pointerHeld else { return }
            self.logger.warning("pointer held >1s without release — auto-releasing")
            self.releasePointer(replay: true)
        }
        holdSafety?.cancel()
        holdSafety = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// Called when a pending edge rest is claimed into a continuous gesture:
    /// the hold may last arbitrarily long, so cancel the 1 s safety.
    func pointerClaimed() {
        holdSafety?.cancel()
        holdSafety = nil
    }

    func releasePointer(replay: Bool) {
        guard pointerHeld else { return }
        pointerHeld = false
        holdSafety?.cancel()
        holdSafety = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        guard replay, pointerDelta != (0, 0) else {
            pointerDelta = (0, 0)
            return
        }
        var pos = CGEvent(source: nil)?.location ?? NSEvent.mouseLocation
        pos.x += pointerDelta.dx
        pos.y += pointerDelta.dy
        let bounds = NSScreen.screens.map(\.frame).reduce(NSRect()) { $0.union($1) }
        pos.x = min(max(pos.x, bounds.minX), bounds.maxX - 1)
        pos.y = min(max(pos.y, bounds.minY), bounds.maxY - 1)
        CGWarpMouseCursorPosition(pos)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pos, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        pointerDelta = (0, 0)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard enabled else { return Unmanaged.passUnretained(event) }

        switch type {
        case .leftMouseDown:
            if let trig = consumeClick() {
                swallowingLeftUp = true
                if trig == .click(fingers: 4) {
                    var g = FourFingerClickGate(threshold: clickForce())
                    g.begin(at: CACurrentMediaTime())
                    pending4 = (g, trig, CACurrentMediaTime(), "none")
                    return nil
                }
                DispatchQueue.main.async { self.onClickTrigger(trig) }
                return nil
            }
        case .leftMouseUp:
            if var p = pending4 {
                swallowingLeftUp = false
                let fired = p.gate.end(at: CACurrentMediaTime())
                if fired {
                    p.reason = "fallback"
                    if p.gate.pressureEvents == 0, !loggedNoPressure {
                        loggedNoPressure = true
                        logger.notice("click4: no pressure events")
                    }
                }
                pending4 = p
                reportClick4()
                if fired {
                    haptic()
                    let trig = p.trig
                    DispatchQueue.main.async { self.onClickTrigger(trig) }
                }
                pending4 = nil
                return nil
            }
            if swallowingLeftUp { swallowingLeftUp = false; return nil }
        case .rightMouseDown:
            if suppressesSecondaryClick?() == true {
                swallowingRightUp = true
                return nil
            }
        case .rightMouseUp:
            if swallowingRightUp { swallowingRightUp = false; return nil }
        case .mouseMoved, .leftMouseDragged:
            if pointerHeld {
                pointerDelta.dx += event.getDoubleValueField(.mouseEventDeltaX)
                pointerDelta.dy += event.getDoubleValueField(.mouseEventDeltaY)
                if event.location != frozenPoint {
                    CGWarpMouseCursorPosition(frozenPoint)
                    event.location = frozenPoint
                }
            }
        default:
            if type.rawValue == 34, var p = pending4,
               let ns = NSEvent(cgEvent: event) {
                if p.gate.pressure(Double(ns.pressure), stage: ns.stage) {
                    p.reason = ns.stage >= 2 ? "stage" : "pressure"
                    pending4 = p
                    reportClick4()
                    haptic()
                    let trig = p.trig
                    DispatchQueue.main.async { self.onClickTrigger(trig) }
                } else {
                    pending4 = p
                }
            }
            break
        }
        return Unmanaged.passUnretained(event)
    }

    private func haptic() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    private func reportClick4() {
        guard debug, let p = pending4 else { return }
        let g = p.gate
        logger.notice("click4: pressureEvents=\(g.pressureEvents) maxPressure=\(g.maxPressure, format: .fixed(precision: 2)) maxStage=\(g.maxStage) fired=\(g.fired) reason=\(p.reason) durationMs=\((CACurrentMediaTime() - p.beganAt) * 1000, format: .fixed(precision: 0))")
    }
}
