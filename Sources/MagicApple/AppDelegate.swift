import AppKit
import MagicCore
import os
import PrivateBridge

final class AppDelegate: NSObject, NSApplicationDelegate {
    let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
    var mt: MultitouchService?
    private var tap: EventTapService?
    var executor: ActionExecutor?
    private var calibrators: [String: Calibrator] = [:]
    var touchBar: TouchBarController?
    private var statusMenu: StatusMenu?
    private var btt: BTTWatcher?
    private let fan = FanService()
    private var lidMonitor: LidMonitor?
    var charge: ChargeService?
    var memory: MemoryService?
    private var memoryWindow: MemoryWindow?
    var airPods: AirPodsService?
    var hotkeys: HotkeyService?
    private var airPodsWindow: AirPodsShortcutsWindow?
    private var permissionTimer: Timer?
    private let store = ConfigStore.shared
    private lazy var defaults = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")
    private lazy var debug = defaults?.bool(forKey: "debugGestures") ?? false

    private var gesturesEnabled: Bool {
        get { defaults?.object(forKey: "gesturesEnabled") as? Bool ?? true }
        set { defaults?.set(newValue, forKey: "gesturesEnabled") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hand-off: relaunch under our LaunchAgent so the launchd
        // KeepAlive watchdog covers Finder/Spotlight/open launches too.
        // Only when launch-at-login is on and nothing is obviously wrong —
        // any failure falls back to running here, unmonitored.
        let spawnedByAgent = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
            == "dev.magicapple.MagicApple.agent"
        let myPID = ProcessInfo.processInfo.processIdentifier
        func otherInstance() -> NSRunningApplication? {
            guard let bid = Bundle.main.bundleIdentifier else { return nil }
            return NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .first { $0.processIdentifier != myPID }
        }
        func attemptAgentHandoff(reason: String) -> Bool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["kickstart", "gui/\(getuid())/dev.magicapple.MagicApple.agent"]
            do {
                try p.run()
                p.waitUntilExit()
                // kickstart returns before the spawn — confirm an agent
                // instance actually appeared (spawn can still fail) for
                // up to 3 s before trusting the hand-off.
                guard p.terminationStatus == 0 else {
                    logger.error("agent hand-off (\(reason, privacy: .public)): kickstart exited \(p.terminationStatus)")
                    return false
                }
                for _ in 0..<30 where otherInstance() == nil { usleep(100_000) }
                if let other = otherInstance() {
                    other.activate()
                    return true
                }
                logger.error("agent hand-off (\(reason, privacy: .public)): no instance spawned")
                return false
            } catch {
                logger.error("agent hand-off (\(reason, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        LaunchAtLogin.migrateIfNeeded()
        LaunchAtLogin.repairIfNeeded()
        if !spawnedByAgent,
           Bundle.main.bundleIdentifier != nil,
           LaunchAtLogin.enabled,
           !CommandLine.arguments.contains("--no-handoff"),
           !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            if attemptAgentHandoff(reason: "launch") {
                exit(0)
            }
            // Spawn can keep failing on a stale submitted job after the
            // bundle was replaced (launchd EX_CONFIG loop) — re-register
            // once BTM has re-scanned and retry with bounded backoff.
            var retries: [TimeInterval] = [15, 45, 90]
            func scheduleHandoffRetry() {
                guard let delay = retries.first else {
                    self.logger.error("agent hand-off: retries exhausted — running unmonitored")
                    return
                }
                retries.removeFirst()
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    LaunchAtLogin.refresh()
                    if attemptAgentHandoff(reason: "retry") {
                        exit(0)
                    }
                    scheduleHandoffRetry()
                }
            }
            scheduleHandoffRetry()
        }

        // Single instance: the LaunchAgent KeepAlive respawns us after a
        // crash — never run two. exit(0) so launchd doesn't loop.
        if otherInstance() != nil {
            if spawnedByAgent {
                // A launchd respawn can overlap the still-dying previous
                // instance — give it up to 3 s to go away (re-query each
                // poll: isTerminated on a stale object can lag).
                var waited = 0
                while waited < 30, let o = otherInstance(), !o.isTerminated {
                    usleep(100_000)
                    waited += 1
                }
                if let o = otherInstance(), !o.isTerminated {
                    o.activate()
                    exit(0)
                }
            } else {
                otherInstance()?.activate()
                exit(0)
            }
        }

        // Self-heal a stale agent registration: the BTM job's LWCR binds
        // the binary from registration time, so after an update every
        // login spawn fails EX_CONFIG until re-registered. The refresh
        // must run OUTSIDE this job (unregister() kills the job's
        // children) — spawn `launchctl asuser` fire-and-forget.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            self?.healAgentRegistration()
        }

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
        tap.scrollInvert = { (self.store.config.scrollInvertVertical,
                              self.store.config.scrollInvertHorizontal) }
        tap.trackpadTouched = { [weak self] in
            guard let mt = self?.mt, mt.hasTrackpads else { return nil }
            return mt.trackpadTouched(within: 0.15)
        }
        executor.eventTap = tap
        self.tap = tap
        startPermissionsFlow()

        let tb = TouchBarController(widgets: config.touchBar)
        if tb.available {
            tb.present()
            touchBar = tb
            if debug { logger.notice("DFR symbols resolved: \(PBDFRSymbolsResolved())") }
            #if DEBUG
            if CommandLine.arguments.contains("--touchbar-cycle") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    tb.minimize()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { tb.present() }
                }
            }
            #endif
        } else {
            logger.notice("Touch Bar unavailable on this machine")
        }

        let btt = BTTWatcher()
        btt.onChange = { _ in }
        self.btt = btt

        statusMenu = makeStatusMenu()

        fan.mode = store.config.fanMode
        fan.debugEnabled = debug
        fan.start()

        let lid = LidMonitor()
        lid.onChange = { [weak self] closed in self?.fan.setHold(.lid, closed) }
        lid.start()
        lidMonitor = lid

        let ch = ChargeService()
        ch.debugEnabled = debug
        ch.onUpdate = { [weak self] snap, ev in
            guard let self else { return }
            statusMenu?.refreshHeader()
            statusMenu?.setAlert(.charge, snap.problem != nil)
            touchBar?.setChargeAlert(ch.touchBarCap(snap))
            #if DEBUG
            if CommandLine.arguments.contains("--charge-demo") {
                var line = "charge-demo: \(ch.menuLines().joined(separator: " | "))"
                if let ev { line += "  EVENT=\(ev)" }
                FileHandle.standardOutput.write((line + "\n").data(using: .utf8)!)
            }
            #endif
            if let ev {
                switch ev {
                case .alert:
                    ch.notifier.post(id: Notifier.chargeID,
                                     title: "Sạc không đủ công suất",
                                     body: ch.alertBody(snap))
                case .recovered:
                    ch.notifier.post(id: Notifier.chargeID,
                                     title: "Sạc đã ổn",
                                     body: ch.recoveredBody(snap))
                }
            }
        }
        ch.start()
        charge = ch

        let mem = MemoryService()
        mem.notifier = ch.notifier
        mem.onUpdate = { [weak self] a, ev in
            guard let self else { return }
            statusMenu?.refreshHeader()
            statusMenu?.setAlert(.memory, a.recommendation != .none)
            #if DEBUG
            if CommandLine.arguments.contains("--memory-demo") {
                var line = "memory-demo: \(mem.menuLines().joined(separator: " | "))"
                if let ev { line += "  EVENT=\(ev)" }
                FileHandle.standardOutput.write((line + "\n").data(using: .utf8)!)
            }
            #endif
        }
        mem.onShowDetails = { [weak self] in self?.showMemory() }
        mem.start()
        memory = mem

        let airPods = AirPodsService()
        self.airPods = airPods
        let modeIcons = ModeIcons()
        airPods.onUpdate = { [weak self] in
            guard let self else { return }
            if let tid = airPods.targetDeviceID,
               let dev = airPods.deviceList.first(where: { $0.id == tid }) {
                self.touchBar?.setAirPods(
                    cap: dev.mode?.touchBarCap ?? "…",
                    modeIcon: dev.mode.flatMap { modeIcons.image(productID: dev.productID, mode: $0) },
                    symbolName: airPods.symbolName(for: dev),
                    visible: true)
            } else {
                self.touchBar?.setAirPods(cap: "", modeIcon: nil,
                                          symbolName: "airpods", visible: false)
            }
        }
        touchBar?.onAirPodsTap = { [weak self] in
            self?.airPods?.cycle(on: nil)
        }
        airPods.start()

        let hk = HotkeyService()
        hk.onFire = { [weak self] slot in
            guard let self, let tid = self.airPods?.targetDeviceID else { return }
            switch slot {
            case .cycle: self.airPods?.cycle(on: tid)
            case .off: self.airPods?.set(.off, on: tid)
            case .noiseCancellation: self.airPods?.set(.noiseCancellation, on: tid)
            case .transparency: self.airPods?.set(.transparency, on: tid)
            case .adaptive: self.airPods?.set(.adaptive, on: tid)
            }
        }
        hk.onConflictsChanged = { [weak self] in
            self?.airPodsWindow?.conflicts = self?.hotkeys?.conflicts ?? [:]
        }
        hk.registerAll(store.config.airPodsHotkeys)
        self.hotkeys = hk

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

        #if DEBUG
        if CommandLine.arguments.contains("--volume-selftest") {
            runVolumeSelftest()
        }
        if CommandLine.arguments.contains("--volume-bench") {
            runVolumeBench()
        }
        if CommandLine.arguments.contains("--touchbar-glow-demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self.runGlowDemo() }
        }
        if CommandLine.arguments.contains("--temps-trace") {
            runTempsTrace()
        }
        if CommandLine.arguments.contains("--charge-demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self.runChargeDemo() }
        }
        if CommandLine.arguments.contains("--memory-demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self.runMemoryDemo() }
        }
        if CommandLine.arguments.contains("--scroll-repost-selftest") {
            tap.selfTestScrollRepost = true
        }
        if CommandLine.arguments.contains("--airpods-selftest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { self.runAirPodsSelftest() }
        }
        if CommandLine.arguments.contains("--multitouch-restart-stress") {
            runMultitouchRestartStress()
        }
        #endif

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
        lidMonitor?.stop()
        charge?.stop()
        memory?.stop()
        fan.shutdown()
    }

    // MARK: - permissions

    private func healAgentRegistration() {
        guard LaunchAtLogin.intent,
              LaunchAtLogin.registeredStamp != LaunchAtLogin.currentStamp else { return }
        let exe = Bundle.main.executableURL?.path
            ?? "/Applications/MagicApple.app/Contents/MacOS/MagicApple"
        logger.notice("agent registration stamp stale (\(LaunchAtLogin.registeredStamp ?? "nil", privacy: .public) != \(LaunchAtLogin.currentStamp, privacy: .public)) — self-healing")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["asuser", "\(getuid())", exe, "--refresh-login-item"]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.logger.notice("self-heal result: agentRegisteredStamp=\(LaunchAtLogin.registeredStamp ?? "nil", privacy: .public)")
        }
    }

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
            if let warn = self?.fan.conflictWarning { w.append(warn) }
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
        menu.chargeLines = { [weak self] in self?.charge?.menuLines() ?? [] }
        menu.memoryLines = { [weak self] in self?.memory?.menuLines() ?? [] }
        menu.onShowMemory = { [weak self] in self?.showMemory() }
        menu.onMenuOpenChanged = { [weak self] open in
            self?.charge?.setFastSampling(open) }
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
        menu.scrollInvertVertical = { [weak self] in self?.store.config.scrollInvertVertical ?? false }
        menu.scrollInvertHorizontal = { [weak self] in self?.store.config.scrollInvertHorizontal ?? false }
        menu.onToggleScrollInvertVertical = { [weak self] on in self?.store.setScrollInvertVertical(on) }
        menu.onToggleScrollInvertHorizontal = { [weak self] on in self?.store.setScrollInvertHorizontal(on) }
        menu.onInstallHelper = { [weak self] in self?.runHelperScript("fan-install.sh") }
        menu.onUninstallHelper = { [weak self] in self?.runHelperScript("fan-uninstall.sh") }
        menu.airPodsDevices = { [weak self] in self?.airPods?.deviceList ?? [] }
        menu.airPodsHotkeys = { [weak self] in
            self?.store.config.airPodsHotkeys ?? AirPodsHotkeys() }
        menu.onAirPodsMode = { [weak self] id, mode in self?.airPods?.set(mode, on: id) }
        menu.onAirPodsShortcuts = { [weak self] in self?.showAirPodsShortcuts() }
        return menu
    }

    func showAirPodsShortcuts() {
        let w = airPodsWindow ?? AirPodsShortcutsWindow(
            hotkeys: store.config.airPodsHotkeys)
        w.conflicts = hotkeys?.conflicts ?? [:]
        w.onSave = { [weak self] hk in
            self?.store.setAirPodsHotkeys(hk)
            self?.hotkeys?.registerAll(hk)
            w.conflicts = self?.hotkeys?.conflicts ?? [:]
        }
        w.onSuspend = { [weak self] on in
            guard let self, let hk = self.hotkeys else { return }
            hk.suspend(on, config: self.store.config.airPodsHotkeys)
        }
        airPodsWindow = w
        w.present()
    }

    func showMemory() {
        guard let memory else { return }
        let w = memoryWindow ?? MemoryWindow(model: memory.model)
        memoryWindow = w
        w.present()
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
