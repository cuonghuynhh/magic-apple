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
    private let fan = FanService()
    private var fanConflict = false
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
        tap.click4ForceRatio = { self.store.config.fourFingerClickForceRatio }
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

        fan.mode = store.config.fanMode
        fan.debugEnabled = debug
        fan.onConflict = { [weak self] in
            self?.fanConflict = true
            self?.store.setFanMode(.apple)
        }
        fan.start()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.executor?.cancelAll()
                KeySynth.releaseAllHeld()
                self?.fan.suspendForSleep()
            }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.touchBar?.refreshAfterWake()
                self?.fan.resumeFromWake()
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
        fan.shutdown()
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
            if self?.fanConflict == true {
                w.append("Một app khác đang điều khiển quạt (Vorssaint?) — hãy tắt Fan Control của nó")
            }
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
        menu.fanStatus = { [weak self] in self?.fan.statusLine ?? "Quạt: —" }
        menu.fanMode = { [weak self] in self?.store.config.fanMode ?? .apple }
        menu.helperInstalled = { [weak self] in self?.fan.helperInstalled ?? false }
        menu.helperReachable = { [weak self] in self?.fan.reachable ?? false }
        menu.helperVersionText = { [weak self] in self?.fan.helperVersion ?? "" }
        menu.helperMismatch = { [weak self] in
            (self?.fan.helperVersion).map { $0 != fanHelperVersion } ?? false }
        menu.onSetFanMode = { [weak self] m in
            self?.store.setFanMode(m)
            self?.fan.mode = m
        }
        menu.onInstallHelper = { [weak self] in self?.runHelperScript("fan-install.sh") }
        menu.onUninstallHelper = { [weak self] in self?.runHelperScript("fan-uninstall.sh") }
        return menu
    }

    private func runHelperScript(_ name: String) {
        guard let path = Bundle.main.path(forResource: name, ofType: nil) else {
            logger.warning("missing bundled script \(name, privacy: .public)")
            return
        }
        let src = "do shell script \"sh '\(path)'\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", src]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        p.terminationHandler = { [weak self] proc in
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                guard let self else { return }
                if proc.terminationStatus != 0 {
                    let msg = String(decoding: data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    self.logger.warning("helper script \(name, privacy: .public): \(msg, privacy: .public)")
                } else {
                    self.fan.connect()
                }
            }
        }
        do {
            try p.run()
        } catch {
            logger.warning("helper script \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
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
    /// well the paced media keys track the target T. `--volume-bench` only.
    private func runVolumeBench() {
        guard let executor else { return }
        let trig = Trigger.edgeSlide(edge: .left, fingers: 1)
        let geo = DeviceGeometry(widthMM: 127, heightMM: 77)
        let orig = VolumeController.currentVolume() ?? 0.5
        let start = min(max(orig, 0.30), 0.55)
        if abs(start - orig) > 1e-4 { VolumeController.setImmediate(start) }
        KeySynth.mediaKeysPosted = 0

        var readings: [(Double, Double, Double)] = []
        var target = start
        var sampling = true
        let lock = NSLock()
        DispatchQueue.global(qos: .userInteractive).async {
            while true {
                lock.lock(); let run = sampling; lock.unlock()
                if !run { return }
                if let v = VolumeController.currentVolume() {
                    let t = CACurrentMediaTime()
                    lock.lock(); readings.append((t, v, VolumeDriver.lastT)); lock.unlock()
                }
                usleep(2000)
            }
        }

        func send(_ events: [GestureEvent]) {
            executor.handle(deviceKey: "bench", geometry: geo, events: events, mtOffset: 0)
        }

        /// One leg: `totalMM` over `steps` samples spaced `interval` s.
        /// Returns metrics via `report`.
        func leg(at t0: Double, label: String, totalMM: Double, steps: Int,
                 interval: Double, report: @escaping (String) -> Void, next: @escaping () -> Void) {
            let dir = totalMM > 0 ? 1.0 : -1.0
            send([.continuousBegan(trig)])
            let beganAt = CACurrentMediaTime()
            let legStartT = VolumeDriver.lastT
            lock.lock(); let mark = readings.count; lock.unlock()
            var keysBefore = 0, timeoutsBefore = 0, jumpsBefore = 0
            keysBefore = KeySynth.mediaKeysPosted
            timeoutsBefore = VolumeDriver.totalTimeouts
            jumpsBefore = VolumeDriver.totalReversals
            let finishedBefore = VolumeDriver.finishedCount
            for i in 1...steps {
                let d = totalMM / Double(steps)
                DispatchQueue.main.asyncAfter(deadline: .now() + t0 + interval * Double(i)) {
                    target = VolumeMath.apply(current: target, deltaYMM: d, heightMM: geo.heightMM)
                    send([.continuousChanged(trig, ContinuousSample(deltaMM: [0, d], minX: 0, maxX: 0, timestamp: CACurrentMediaTime()))])
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t0 + interval * Double(steps)) {
                send([.continuousEnded(trig)])
                let endAt = CACurrentMediaTime()
                // wait until the driver goes idle (max 3 s)
                var n = 0
                Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
                    n += 1
                    let now = CACurrentMediaTime()
                    let settled = VolumeDriver.finishedCount > finishedBefore
                    if settled || n > 150 || now - endAt > 3 {
                        timer.invalidate()
                        lock.lock()
                        let seg = Array(readings[mark...])
                        var changes = 0
                        var backwards = 0
                        var maxErr = 0.0
                        var lastV = seg.first?.1 ?? start
                        var lastChangeT = beganAt
                        for (t, v, drvT) in seg where t <= now {
                            if abs(v - lastV) > 0.005 {
                                changes += 1
                                if (v - lastV) * dir < 0 { backwards += 1 }
                                lastChangeT = t
                                lastV = v
                            }
                            maxErr = max(maxErr, abs(v - drvT))
                        }
                        lock.unlock()
                        let dur = min(endAt, lastChangeT) - beganAt
                        let rate = dur > 0 ? Double(changes) / dur : 0
                        let catchUp = max(0, lastChangeT - endAt) * 1000
                        var dump = ""
                        var pv = start
                        for (t, v, _) in seg where t <= now && abs(v - pv) > 0.001 {
                            dump += String(format: " %.3f@%.0f", v, (t - beganAt) * 1000)
                            pv = v
                        }
                        try? (dump + "\n").write(toFile: "/tmp/vtrace-\(label).txt", atomically: true, encoding: .utf8)
                        let r = String(format: "%@: updates=%.0f/s maxErr=%.3f catchUp=%.0fms keys=%d reversals=%d timeouts=%d backwards=%d dT=%.3f dV=%.3f",
                                       label, rate, maxErr, catchUp,
                                       KeySynth.mediaKeysPosted - keysBefore,
                                       VolumeDriver.totalReversals - jumpsBefore,
                                       VolumeDriver.totalTimeouts - timeoutsBefore, backwards,
                                       VolumeDriver.lastT - legStartT, lastV - (seg.first?.1 ?? start))
                        report(r)
                        next()
                    }
                }
            }
        }

        logger.notice("volume bench: start=\(start, format: .fixed(precision: 3))")
        // steady: 0.4 of range (30.8 mm) over 1.0 s @8 ms, then back
        leg(at: 1.0, label: "steady-up", totalMM: 30.8, steps: 125, interval: 0.008,
            report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
            leg(at: 0.4, label: "steady-down", totalMM: -30.8, steps: 125, interval: 0.008,
                report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                // fast: 0.4 of range over 150 ms @8 ms, then back
                leg(at: 0.4, label: "fast-up", totalMM: 30.8, steps: 18, interval: 0.008,
                    report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                    leg(at: 0.4, label: "fast-down", totalMM: -30.8, steps: 18, interval: 0.008,
                        report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                        leg(at: 0.4, label: "flick", totalMM: 30.8, steps: 12, interval: 0.008,
                            report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                            leg(at: 0.4, label: "slow", totalMM: -30.8, steps: 100, interval: 0.02,
                                report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                                    if abs(start - orig) > 1e-4 { VolumeController.setImmediate(orig) }
                                    lock.lock(); sampling = false; lock.unlock()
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
