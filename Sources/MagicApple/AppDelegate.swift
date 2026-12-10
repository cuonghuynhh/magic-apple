import AppKit
import MagicCore
import os
import PrivateBridge

final class AppDelegate: NSObject, NSApplicationDelegate {
    let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
    private var mt: MultitouchService?
    private var tap: EventTapService?
    var executor: ActionExecutor?
    private var calibrators: [String: Calibrator] = [:]
    var touchBar: TouchBarController?
    private var statusMenu: StatusMenu?
    private var btt: BTTWatcher?
    private let fan = FanService()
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
