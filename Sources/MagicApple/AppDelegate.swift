import AppKit
import MagicCore
import os
import PrivateBridge

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
    private var mt: MultitouchService?
    private var tap: EventTapService?
    private var executor: ActionExecutor?
    private let volume = VolumeController()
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
        let executor = ActionExecutor(config: { self.store.config }, volume: volume)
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
            if let pl = ProcessInfo.processInfo.environment["TOUCHBAR_PLACEMENT"],
               let v = Int32(pl) {
                tb.presentPlacement = Int(v)
            }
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
            guard let g = self.volume.beginGesture() else {
                self.logger.notice("volume selftest: unsupported output device")
                return
            }
            let before = g.startVolume
            self.logger.notice("volume selftest: before=\(before, format: .fixed(precision: 3))")
            self.volume.setVolume(g, before + 0.05)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.volume.setVolume(g, before)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.volume.endGesture()
                    let after = self.volume.readVolume(g)
                    self.logger.notice("volume selftest: after=\(after ?? -1, format: .fixed(precision: 3))")
                }
            }
        }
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
