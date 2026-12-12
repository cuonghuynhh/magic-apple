import AppKit
import QuartzCore
import CoreGraphics
import MagicCore
import PrivateBridge
import os

final class EventTapService {
    private let consumeClick: () -> (Trigger, GestureEngine.Click4Info?)?
    private let onClickTrigger: (Trigger) -> Void
    var suppressesSecondaryClick: (() -> Bool)?
    /// Mouse-only scroll inversion toggles (vertical, horizontal).
    var scrollInvert: (() -> (vertical: Bool, horizontal: Bool))?
    /// nil → no trackpads enumerated → continuous scrolls treated as
    /// trackpad (we never invert a trackpad by accident).
    var trackpadTouched: (() -> Bool?)?
    private var scrollClassifier = ScrollSourceClassifier()
    private let senderResolver = ScrollSenderResolver()
    var enabled = true
    private(set) var pointerDelta: (dx: Double, dy: Double) = (0, 0)

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pointerHeld = false
    private var frozenPoint = CGPoint.zero
    private var holdSafety: DispatchWorkItem?
    private var swallowingLeftUp = false
    private var swallowingRightUp = false
    var click4ForceRatio: () -> Double = { 1.0 }
    private lazy var debug = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")?.bool(forKey: "debugGestures") ?? false
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "eventtap")

    init(consumeClick: @escaping () -> (Trigger, GestureEngine.Click4Info?)?, onClickTrigger: @escaping (Trigger) -> Void) {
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
            (1 << CGEventType.scrollWheel.rawValue)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<EventTapService>.fromOpaque(refcon).takeUnretainedValue()
                .handle(proxy: proxy, type: type, event: event)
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

    private func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .scrollWheel { return handleScroll(event, proxy: proxy) }
        guard enabled else { return Unmanaged.passUnretained(event) }

        switch type {
        case .leftMouseDown:
            if let (trig, info) = consumeClick() {
                swallowingLeftUp = true
                let (fire, reason) = info.map { $0.evaluate(forceRatio: click4ForceRatio()) } ?? (true, .ok)
                if let info { reportClick4(info, fired: fire, reason: reason) }
                if fire {
                    haptic()
                    DispatchQueue.main.async { self.onClickTrigger(trig) }
                }
                return nil
            }
        case .leftMouseUp:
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
            break
        }
        return Unmanaged.passUnretained(event)
    }

    /// Marker on events we repost so we never rewrite our own output
    /// (tapPostEvent already inserts after us — belt and suspenders).
    private static let repostMarker: Int64 = 0x4D41474943   // "MAGIC"
    #if DEBUG
    /// --scroll-repost-selftest: treat posted synthetic scrolls as mouse so
    /// the repost path can be exercised without real hardware.
    var selfTestScrollRepost = false
    #endif

    /// Mouse-originated scrolls get the enabled axes flipped (the macOS
    /// "Natural scrolling" setting is left alone, so trackpads are
    /// unaffected). Runs even when gestures are disabled.
    /// Attribution: the HID sender ID → I/O Registry lookup (primary); the
    /// MT-touch heuristic is the fallback when the sender can't be
    /// resolved. Events posted by other apps are left alone.
    /// Continuous events (Magic Mouse) can't be edited in place — delivery
    /// recomputes deltas from the embedded IOHIDEvent — so they are
    /// swallowed and reposted; discrete wheel events are edited in place.
    private func handleScroll(_ event: CGEvent, proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        guard let inv = scrollInvert?(), inv.vertical || inv.horizontal else {
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.repostMarker {
            return Unmanaged.passUnretained(event)
        }
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let hid = PBCopyScrollHIDEvent(event)?.takeRetainedValue()
        var isMouse: Bool?
        var how = "heuristic"
        if let hid {
            let sender = PBHIDSenderID(hid)
            if sender != 0, let trackpad = senderResolver.isTrackpad(sender: sender) {
                isMouse = !trackpad
                how = "sender"
            }
        }
        #if DEBUG
        if isMouse == nil, selfTestScrollRepost { isMouse = true; how = "selftest" }
        #endif
        if isMouse == nil {
            // Posted by another app (synthetic event) → don't touch it.
            guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else {
                return Unmanaged.passUnretained(event)
            }
            let touched = trackpadTouched?() ?? true   // no trackpads → don't invert continuous
            isMouse = scrollClassifier.classify(
                isContinuous: continuous,
                scrollPhase: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                momentumPhase: Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase)),
                trackpadTouched: touched) == .mouse
        }
        guard isMouse == true else { return Unmanaged.passUnretained(event) }
        if continuous {
            return repostScroll(event, proxy: proxy, inv: inv, how: how)
        }
        if inv.vertical { negateAxis(event, axis: 1) }
        if inv.horizontal { negateAxis(event, axis: 2) }
        logger.debug("scroll invert: discrete src=\(how, privacy: .public) d=(\(event.getIntegerValueField(.scrollWheelEventDeltaAxis1)),\(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)))")
        return Unmanaged.passUnretained(event)
    }

    /// Swallow `event` and post a synthetic replacement right after our tap
    /// carrying the same phases/location/flags but with the enabled axes'
    /// Delta/FixedPt/Point deltas negated (ScrollRewrite decides values).
    private func repostScroll(_ event: CGEvent, proxy: CGEventTapProxy,
                              inv: (vertical: Bool, horizontal: Bool),
                              how: String) -> Unmanaged<CGEvent>? {
        guard let fresh = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                  wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0) else {
            return Unmanaged.passUnretained(event)
        }
        fresh.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        fresh.setIntegerValueField(.scrollWheelEventScrollPhase,
                                   value: event.getIntegerValueField(.scrollWheelEventScrollPhase))
        fresh.setIntegerValueField(.scrollWheelEventMomentumPhase,
                                   value: event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        fresh.location = event.location
        fresh.flags = event.flags
        fresh.timestamp = event.timestamp
        let count = event.getIntegerValueField(.scrollWheelEventScrollCount)
        if count != 0 { fresh.setIntegerValueField(.scrollWheelEventScrollCount, value: count) }
        let before = ScrollFields(
            delta1: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
            delta2: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
            fixed1: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
            fixed2: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
            point1: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
            point2: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
            phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
            momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        let out = ScrollRewrite.rewrite(before, invertV: inv.vertical, invertH: inv.horizontal)
        // DeltaAxis first — macOS recomputes fixed/point from it.
        fresh.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: out.delta1)
        fresh.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: out.fixed1)
        fresh.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: out.point1)
        fresh.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: out.delta2)
        fresh.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: out.fixed2)
        fresh.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: out.point2)
        fresh.setIntegerValueField(.eventSourceUserData, value: Self.repostMarker)
        fresh.tapPostEvent(proxy)
        logger.debug("scroll repost: src=\(how, privacy: .public) phase=\(out.phase) mom=\(out.momentum) pt=(\(before.point1),\(before.point2))→(\(out.point1),\(out.point2))")
        return nil
    }

    /// In-place negation for discrete wheel events (no HID recompute issue).
    /// Order: DeltaAxis first — writing it recomputes fixed/point.
    private func negateAxis(_ event: CGEvent, axis: Int) {
        let delta: CGEventField = axis == 1 ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2
        let fixed: CGEventField = axis == 1 ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2
        let point: CGEventField = axis == 1 ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2
        event.setIntegerValueField(delta, value: -event.getIntegerValueField(delta))
        event.setDoubleValueField(fixed, value: -event.getDoubleValueField(fixed))
        event.setIntegerValueField(point, value: -event.getIntegerValueField(point))
    }

    private func haptic() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    private func reportClick4(_ i: GestureEngine.Click4Info, fired: Bool,
                              reason: GestureEngine.Click4Info.Reason) {
        guard debug else { return }
        logger.notice("click4: fired=\(fired) reason=\(reason.rawValue, privacy: .public) rest=\(i.rest, format: .fixed(precision: 0)) lastLiftMs=\(i.lastLift, format: .fixed(precision: 0)) sizeSum=\(i.sizeSum, format: .fixed(precision: 2)) baseline=\(i.baseline, format: .fixed(precision: 2)) ratio=\(i.ratio, format: .fixed(precision: 2))")
    }
}
