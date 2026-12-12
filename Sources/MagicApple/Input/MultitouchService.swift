import AppKit
import CoreGraphics
import IOKit
import MagicCore
import os
import PrivateBridge

final class MultitouchService {
    private final class Dev {
        let key: String
        let device: UnsafeMutableRawPointer
        var engine: GestureEngine
        var mtOffset = 0.0          // mtTimestamp - CACurrentMediaTime at last frame
        var lastFrameMediaT = 0.0
        var lastTouchMediaT = 0.0   // CACurrentMediaTime of last non-empty frame
        var badFrameLogged = false
        var touchFrames = 0
        var fpsWindowT = 0.0
        var pts: [Touch] = []       // reused per frame to avoid per-frame allocation

        init(key: String, device: UnsafeMutableRawPointer, engine: GestureEngine) {
            self.key = key
            self.device = device
            self.engine = engine
        }
    }

    private var devices: [Dev] = []
    private let config: () -> AppConfig
    private let thresholdsFor: (String) -> Thresholds
    private let onEvents: (_ deviceKey: String, _ geometry: DeviceGeometry, _ events: [GestureEvent], _ mtOffset: Double) -> Void
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "multitouch")
    private let debug = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")?.bool(forKey: "debugGestures") ?? false
    private var tickTimer: DispatchSourceTimer?
    private var wakeObservers: [NSObjectProtocol] = []
    private var ioPort: IONotificationPortRef?
    private var ioIterators: [io_iterator_t] = []
    private var restartWork: DispatchWorkItem?

    var deviceKeys: [String] {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return devices.map(\.key)
    }

    var deviceSummaries: [String] {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return devices.map {
            let g = $0.engine.geometry
            return "\($0.key == "builtin" ? "Built-in" : "External") \(Int(g.widthMM))×\(Int(g.heightMM))mm"
        }
    }

    init(config: @escaping () -> AppConfig, thresholds: @escaping (String) -> Thresholds,
         onEvents: @escaping (String, DeviceGeometry, [GestureEvent], Double) -> Void) {
        self.config = config
        self.thresholdsFor = thresholds
        self.onEvents = onEvents
        lock.initialize(to: os_unfair_lock())
    }

    func start() {
        guard PBMultitouchAvailable() else {
            logger.error("MultitouchSupport unavailable")
            return
        }
        enumerateDevices()
        watchHotPlug()
        // Debounced: wake + the hot-plug notifications that fire right
        // after it collapse into one restart.
        wakeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleRestart(delay: 1.0)
            })
        wakeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                for (key, geo, events) in self.resetAllDetailed() {
                    self.onEvents(key, geo, events, 0)
                }
            })
    }

    func stop() {
        for o in wakeObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        wakeObservers.removeAll()
        stopTickTimer()
        restartWork?.cancel()
        if let p = ioPort { IONotificationPortDestroy(p); ioPort = nil }
        for it in ioIterators { IOObjectRelease(it) }
        ioIterators.removeAll()
        os_unfair_lock_lock(lock)
        let devs = devices
        devices.removeAll()
        os_unfair_lock_unlock(lock)
        for d in devs { PBDeviceStop(d.device) }
    }

    func restart() {
        os_unfair_lock_lock(lock)
        var out: [(String, DeviceGeometry, [GestureEvent])] = []
        var devs: [Dev] = []
        for i in devices.indices {
            let evs = devices[i].engine.reset()
            if !evs.isEmpty { out.append((devices[i].key, devices[i].engine.geometry, evs)) }
            devs.append(devices[i])
        }
        devices.removeAll()
        os_unfair_lock_unlock(lock)
        for (key, geo, evs) in out { onEvents(key, geo, evs, 0) }
        for d in devs { PBDeviceStop(d.device) }
        enumerateDevices()
    }

    func consumeClick() -> (Trigger, GestureEngine.Click4Info?)? {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        let now = CACurrentMediaTime()
        for i in devices.indices {
            if let t = devices[i].engine.consumeClick() {
                return (t, devices[i].engine.fourFingerClickInfo(at: now + devices[i].mtOffset))
            }
        }
        return nil
    }

    func resetAllDetailed() -> [(String, DeviceGeometry, [GestureEvent])] {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        var out: [(String, DeviceGeometry, [GestureEvent])] = []
        for i in devices.indices {
            let evs = devices[i].engine.reset()
            if !evs.isEmpty { out.append((devices[i].key, devices[i].engine.geometry, evs)) }
        }
        updateTickTimerLocked()
        return out
    }

    func suppressesSecondaryClick() -> Bool {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        let now = CACurrentMediaTime()
        for d in devices {
            if d.engine.suppressesSecondaryClick(at: now + d.mtOffset) { return true }
        }
        return false
    }

    /// Any enumerated device touched now or within `seconds` — used by
    /// the event tap to attribute continuous scrolls (Magic Mouse emits
    /// the same phased events as a trackpad).
    func trackpadTouched(within seconds: Double) -> Bool {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        let now = CACurrentMediaTime()
        return devices.contains { $0.lastTouchMediaT > 0 && now - $0.lastTouchMediaT <= seconds }
    }

    /// False when MultitouchSupport is missing or no trackpads were
    /// enumerated — the tap then treats continuous scrolls as trackpad
    /// (safer than inverting a real trackpad).
    var hasTrackpads: Bool {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return !devices.isEmpty
    }

    func setThresholds(_ t: Thresholds, for deviceKey: String) {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        for i in devices.indices where devices[i].key == deviceKey {
            devices[i].engine.thresholds = t
        }
    }

    // MARK: - devices

    private func enumerateDevices() {
        guard let cf = PBCopyDevices()?.takeRetainedValue() else { return }
        for i in 0..<CFArrayGetCount(cf) {
            guard let raw = CFArrayGetValueAtIndex(cf, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            var w = 0.0, h = 0.0
            guard PBDeviceGetSizeMM(device, &w, &h) else { continue }
            let builtin = PBDeviceIsBuiltIn(device)
            if h < 30 { continue }               // Touch Bar digitizer etc, not a trackpad
            if !builtin && w <= h { continue }   // Magic Mouse surface is taller than wide
            var key = builtin ? "builtin" : "ext-\(PBDeviceGetID(device))"
            var n = 2
            while devices.contains(where: { $0.key == key }) { key += "-\(n)"; n += 1 }
            let geometry = DeviceGeometry(widthMM: w, heightMM: h)
            let enabled = Set(config().bindings.filter(\.enabled).map(\.trigger))
            let engine = GestureEngine(geometry: geometry, thresholds: thresholdsFor(key), enabled: enabled)
            os_unfair_lock_lock(lock)
            devices.append(Dev(key: key, device: device, engine: engine))
            os_unfair_lock_unlock(lock)
            if debug {
                logger.notice("device \(key, privacy: .public): family=\(PBDeviceGetFamilyID(device)) builtin=\(builtin) \(w, format: .fixed(precision: 0))×\(h, format: .fixed(precision: 0))mm")
            }
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            PBDeviceStart(device, { dev, touches, count, timestamp, ctx in
                guard let ctx else { return }
                Unmanaged<MultitouchService>.fromOpaque(ctx).takeUnretainedValue()
                    .frame(device: dev, touches: touches, count: Int(count), timestamp: timestamp)
            }, ctx)
        }
    }

    private func frame(device: UnsafeMutableRawPointer?, touches: UnsafePointer<PBTouch>?, count: Int, timestamp: Double) {
        let now = CACurrentMediaTime()
        os_unfair_lock_lock(lock)
        guard let idx = devices.firstIndex(where: { $0.device == device }) else { os_unfair_lock_unlock(lock); return }
        let dev = devices[idx]
        dev.mtOffset = timestamp - now
        dev.lastFrameMediaT = now

        dev.pts.removeAll(keepingCapacity: true)
        dev.pts.reserveCapacity(count)
        var sane = true
        if let touches {
            for i in 0..<count {
                let t = touches[i]
                if t.x < -0.1 || t.x > 1.1 || t.y < -0.1 || t.y > 1.1 { sane = false; break }
                dev.pts.append(Touch(id: t.id, x: Double(t.x), y: Double(t.y), size: Double(t.size), density: Double(t.density)))
            }
        }
        if !sane {
            if !dev.badFrameLogged && debug {
                dev.badFrameLogged = true
                logger.notice("\(dev.key, privacy: .public): dropping frame with out-of-range coordinates")
            }
            os_unfair_lock_unlock(lock)
            return
        }

        // frame-rate logging while touching
        if !dev.pts.isEmpty {
            dev.lastTouchMediaT = now
            dev.touchFrames += 1
            if dev.fpsWindowT == 0 { dev.fpsWindowT = now; dev.touchFrames = 1 }
            if now - dev.fpsWindowT >= 1 {
                if debug { logger.debug("\(dev.key, privacy: .public): \(dev.touchFrames) frames/s while touching") }
                dev.fpsWindowT = now
                dev.touchFrames = 0
            }
        } else {
            dev.fpsWindowT = 0
        }

        let events = dev.engine.process(TouchFrame(timestamp: timestamp, touches: dev.pts))
        updateTickTimerLocked()
        os_unfair_lock_unlock(lock)

        if !events.isEmpty {
            // .notice persists for bug reports; per-frame continuousChanged
            // (edge-slide/tab-scrub) is dropped — it would flood the log.
            if debug {
                let keep = events.filter {
                    if case .continuousChanged = $0 { return false }
                    return true
                }
                if !keep.isEmpty {
                    logger.notice("\(dev.key, privacy: .public): \(String(describing: keep), privacy: .public)")
                }
            }
            let geometry = dev.engine.geometry
            let mtOffset = dev.mtOffset
            DispatchQueue.main.async { self.onEvents(dev.key, geometry, events, mtOffset) }
        }
    }

    // MARK: - tick driver

    private func updateTickTimerLocked() {
        let needs = devices.contains { $0.engine.needsTicks }
        if needs && tickTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
            timer.schedule(deadline: .now() + 0.033, repeating: 0.033)
            timer.setEventHandler { [weak self] in self?.fireTicks() }
            tickTimer = timer
            timer.resume()
        } else if !needs {
            stopTickTimer()
        }
    }

    private func stopTickTimer() {
        tickTimer?.cancel()
        tickTimer = nil
    }

    private func fireTicks() {
        let now = CACurrentMediaTime()
        os_unfair_lock_lock(lock)
        var out: [(String, DeviceGeometry, [GestureEvent])] = []
        for i in devices.indices {
            guard devices[i].engine.needsTicks, now - devices[i].lastFrameMediaT > 0.030 else { continue }
            let evs = devices[i].engine.tick(at: now + devices[i].mtOffset)
            if !evs.isEmpty { out.append((devices[i].key, devices[i].engine.geometry, evs)) }
        }
        updateTickTimerLocked()
        os_unfair_lock_unlock(lock)
        var offsets: [String: Double] = [:]
        for i in devices.indices { offsets[devices[i].key] = devices[i].mtOffset }
        for (key, geo, evs) in out {
            let off = offsets[key] ?? 0
            DispatchQueue.main.async { self.onEvents(key, geo, evs, off) }
        }
    }

    // MARK: - hot plug

    private func watchHotPlug() {
        let port = IONotificationPortCreate(kIOMainPortDefault)
        ioPort = port
        // The run loop source is owned by the port — borrowed reference,
        // never retain/release it (IONotificationPortDestroy disposes both).
        guard let rlSrc = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), rlSrc, .defaultMode)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        for name in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            let type = (name as String)
            var iter: io_iterator_t = 0
            IOServiceAddMatchingNotification(port, type, IOServiceMatching("AppleMultitouchDevice"), { ctx, iter in
                while case let o = IOIteratorNext(iter), o != 0 { IOObjectRelease(o) }
                guard let ctx else { return }
                Unmanaged<MultitouchService>.fromOpaque(ctx).takeUnretainedValue().scheduleRestart()
            }, ctx, &iter)
            while case let o = IOIteratorNext(iter), o != 0 { IOObjectRelease(o) }
            ioIterators.append(iter)
        }
    }

    private func scheduleRestart(delay: TimeInterval = 0.5) {
        DispatchQueue.main.async { [weak self] in
            self?.restartWork?.cancel()
            let work = DispatchWorkItem { self?.restart() }
            self?.restartWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}
