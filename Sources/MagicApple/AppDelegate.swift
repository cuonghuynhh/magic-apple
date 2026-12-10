import AppKit
import MagicCore
import os
import PrivateBridge

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
    private var mt: MultitouchService?
    private var tap: EventTapService?
    private var executor: ActionExecutor?
    private var calibrators: [String: Calibrator] = [:]
    private var touchBar: TouchBarController?
    private var statusMenu: StatusMenu?
    private var btt: BTTWatcher?
    private var permissionTimer: Timer?
    private let store = ConfigStore.shared
    private lazy var defaults = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")
    private lazy var debug = defaults?.bool(forKey: "debugGestures") ?? false

    private var gesturesEnabled: Bool {
        get { defaults?.object(forKey: "gesturesEnabled") as? Bool ?? true }
        set { defaults?.set(newValue, forKey: "gesturesEnabled") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = store.config
        let executor = ActionExecutor(config: { self.store.config })
        executor.tabStepMM = { key in self.store.thresholds(for: key)[.tabStepMM] }
        executor.onCalibrationSignal = { [weak self] key, signal in
            guard let self, self.store.config.calibrationEnabled else { return }
            var c = self.calibrators[key] ?? Calibrator(thresholds: self.store.thresholds(for: key))
            if c.record(signal) {
                self.calibrators[key] = c
                self.store.setThresholds(c.thresholds, for: key)
                self.mt?.setThresholds(c.thresholds, for: key)
            }
        }
        self.executor = executor

        let mt = MultitouchService(
            config: { self.store.config },
            thresholds: { key in self.store.thresholds(for: key) },
            onEvents: { key, geo, events, off in executor.handle(deviceKey: key, geometry: geo, events: events, mtOffset: off) })
        self.mt = mt
        mt.start()
        if debug { logger.notice("devices: \(mt.deviceSummaries.joined(separator: "; "), privacy: .public)") }

        let tap = EventTapService(
            consumeClick: { [weak self] in self?.mt?.consumeClick() },
            onClickTrigger: { trig in
                executor.handle(deviceKey: "", geometry: DeviceGeometry(widthMM: 0, heightMM: 0),
                                events: [.discrete(trig)])
            })
        tap.suppressesSecondaryClick = { [weak self] in self?.mt?.suppressesSecondaryClick() ?? false }
        executor.eventTap = tap
        self.tap = tap
        startPermissionsFlow()

        let tb = TouchBarController(widgets: config.touchBar)
        if tb.available {
            tb.present()
            touchBar = tb
            if debug { logger.notice("DFR symbols resolved: \(PBDFRSymbolsResolved())") }
            if CommandLine.arguments.contains("--touchbar-cycle") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    tb.minimize()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { tb.present() }
                }
            }
        } else {
            logger.notice("Touch Bar unavailable on this machine")
        }

        let btt = BTTWatcher()
        btt.onChange = { _ in }
        self.btt = btt

        statusMenu = makeStatusMenu()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.executor?.cancelAll()
                KeySynth.releaseAllHeld()
            }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.touchBar?.refreshAfterWake()
            }

        if CommandLine.arguments.contains("--volume-selftest") {
            runVolumeSelftest()
        }
        if CommandLine.arguments.contains("--volume-bench") {
            runVolumeBench()
        }

        if store.isFirstRun && !CommandLine.arguments.contains("--no-onboarding") {
            showOnboardingAlert()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        executor?.cancelAll()
        KeySynth.releaseAllHeld()
        tap?.releasePointer(replay: false)
        tap?.stop()
        mt?.stop()
    }

    // MARK: - permissions

    private func startPermissionsFlow() {
        if Permissions.trusted {
            if !(tap?.start() ?? false) {
                logger.warning("Event tap not started — Accessibility permission required")
            }
            return
        }
        Permissions.prompt()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard Permissions.trusted else { return }
            timer.invalidate()
            self.permissionTimer = nil
            if !(self.tap?.start() ?? false) {
                self.logger.warning("Event tap start failed after permission granted")
            }
        }
        permissionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - status menu

    private func makeStatusMenu() -> StatusMenu {
        let menu = StatusMenu()
        menu.warnings = { [weak self] in
            var w: [String] = []
            if self?.btt?.isRunning == true { w.append("BetterTouchTool đang chạy — hãy thoát nó") }
            if !Permissions.trusted { w.append("Cần quyền Accessibility") }
            if !PBMultitouchAvailable() { w.append("Không tải được MultitouchSupport") }
            return w
        }
        menu.gesturesEnabled = { [weak self] in self?.gesturesEnabled ?? true }
        menu.calibrationEnabled = { [weak self] in self?.store.config.calibrationEnabled ?? true }
        menu.launchAtLoginEnabled = { LaunchAtLogin.enabled }
        menu.onToggleGestures = { [weak self] on in self?.setGesturesEnabled(on) }
        menu.onShowTouchBar = { [weak self] in self?.touchBar?.present() }
        menu.onToggleCalibration = { [weak self] on in
            self?.store.setCalibrationEnabled(on)
        }
        menu.onResetCalibration = { [weak self] in
            guard let self else { return }
            self.store.resetCalibration()
            self.calibrators.removeAll()
            self.mt?.deviceKeys.forEach { self.mt?.setThresholds(.default, for: $0) }
        }
        menu.onToggleLaunchAtLogin = { on in LaunchAtLogin.set(on) }
        menu.onOpenConfigDir = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(self.store.directory)
        }
        return menu
    }

    private func setGesturesEnabled(_ on: Bool) {
        gesturesEnabled = on
        guard !on else {
            tap?.enabled = true
            return
        }
        if let mt {
            for (key, geo, events) in mt.resetAllDetailed() {
                executor?.handle(deviceKey: key, geometry: geo, events: events)
            }
        }
        executor?.cancelAll()
        tap?.enabled = false
    }

    // MARK: - volume selftest

    private func runVolumeSelftest() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let before = VolumeController.currentVolume() else {
                self.logger.notice("volume selftest: cannot read volume")
                return
            }
            self.logger.notice("volume selftest: before=\(before, format: .fixed(precision: 3))")
            for _ in 0..<4 { KeySynth.volumeStep(up: true) }
            self.logger.notice("volume selftest: posted 4 up steps")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                for _ in 0..<4 { KeySynth.volumeStep(up: false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let after = VolumeController.currentVolume()
                    self.logger.notice("volume selftest: after=\(after ?? -1, format: .fixed(precision: 3))")
                }
            }
        }
    }

    // MARK: - volume bench

    /// Drives ActionExecutor with synthetic edge-slide events and measures how
    /// fast the system volume tracks the target T. `--volume-bench` only.
    private func runVolumeBench() {
        guard let executor else { return }
        let trig = Trigger.edgeSlide(edge: .left, fingers: 1)
        let geo = DeviceGeometry(widthMM: 127, heightMM: 77)
        let orig = VolumeController.currentVolume() ?? 0.5
        let start = min(max(orig, 0.30), 0.50)
        if abs(start - orig) > 1e-4 { VolumeHybrid.setImmediate(start) }
        KeySynth.mediaKeysPosted = 0

        var readings: [(Double, Double)] = []
        var target: Double = start
        var maxErr = 0.0
        let readingLock = NSLock()
        DispatchQueue.global(qos: .userInteractive).async {
            while true {
                if let v = VolumeController.currentVolume() {
                    let t = CACurrentMediaTime()
                    readingLock.lock()
                    readings.append((t, v))
                    maxErr = max(maxErr, abs(v - target))
                    readingLock.unlock()
                }
                usleep(5000)
            }
        }

        func send(_ events: [GestureEvent]) {
            executor.handle(deviceKey: "bench", geometry: geo, events: events, mtOffset: 0)
        }

        // swipe: `totalMM` in `steps` samples spaced `interval` s
        func swipe(at t0: Double, totalMM: Double, steps: Int, interval: Double, after: @escaping () -> Void) {
            send([.continuousBegan(trig)])
            for i in 1...steps {
                let d = totalMM / Double(steps)
                DispatchQueue.main.asyncAfter(deadline: .now() + t0 + interval * Double(i)) {
                    target = VolumeMath.apply(current: target, deltaYMM: d, heightMM: geo.heightMM)
                    send([.continuousChanged(trig, ContinuousSample(deltaMM: [0, d], minX: 0, maxX: 0, timestamp: CACurrentMediaTime()))])
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t0 + interval * Double(steps)) {
                send([.continuousEnded(trig)])
                after()
            }
        }

        let mode = "hybrid"
        logger.notice("volume bench: mode=\(mode) start=\(start, format: .fixed(precision: 3))")
        // fast: 38.5 mm (0.5 of range) up in 200 ms @8 ms, then back down
        swipe(at: 1.0, totalMM: 38.5, steps: 25, interval: 0.008) { [self] in
            let keysFast = KeySynth.mediaKeysPosted
            let tEnd = CACurrentMediaTime()
            var settle = -1.0
            readingLock.lock()
            for (t, v) in readings where t >= tEnd - 0.01 {
                if abs(v - target) <= 0.01 { settle = max(0, t - tEnd); break }
            }
            readingLock.unlock()
            Process.launchedProcess(launchPath: "/usr/sbin/screencapture", arguments: ["-x", "/tmp/vol-bench-\(mode)-fast.png"])
            logger.notice("bench fast-up: endT=\(self.targetStr(target)) keys=\(keysFast)")
            // settle measured below via loop
            var n = 0
            Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [self] timer in
                n += 1
                if settle < 0 {
                    readingLock.lock()
                    for (t, v) in readings where t >= tEnd - 0.005 {
                        if abs(v - target) <= 0.01 { settle = max(0, t - tEnd); break }
                    }
                    readingLock.unlock()
                }
                if settle >= 0 || n > 50 {
                    timer.invalidate()
                    readingLock.lock(); let me = maxErr; readingLock.unlock()
                    logger.notice("bench fast: settle=\(settle * 1000, format: .fixed(precision: 0))ms maxErr=\(me, format: .fixed(precision: 3)) keys=\(keysFast)")
                    maxErr = 0
                    // fast down
                    swipe(at: 0.3, totalMM: -38.5, steps: 25, interval: 0.008) { [self] in
                        // slow: 19.25 mm up over 2 s @20 ms, then down over 2 s
                        swipe(at: 0.5, totalMM: 19.25, steps: 100, interval: 0.02) { [self] in
                            swipe(at: 0.5, totalMM: -19.25, steps: 100, interval: 0.02) { [self] in
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                                    if abs(start - orig) > 1e-4 { VolumeHybrid.setImmediate(orig) }
                                    logger.notice("volume bench: done, restored to \(orig, format: .fixed(precision: 3)) keys total=\(KeySynth.mediaKeysPosted)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func targetStr(_ t: Double) -> String { String(format: "%.3f", t) }

    // MARK: - onboarding

    private func showOnboardingAlert() {
        let alert = NSAlert()
        alert.messageText = "MagicApple"
        alert.informativeText = """
        Để MagicApple hoạt động:

        1. Cấp quyền Accessibility khi được hỏi.
        2. System Settings → Trackpad → More Gestures → "Swipe between full-screen applications" → chọn "Swipe Left or Right with Four Fingers".
        3. Nếu đang dùng BetterTouchTool, hãy thoát nó.
        """
        alert.alertStyle = .informational
        alert.runModal()
    }
}
