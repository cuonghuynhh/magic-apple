import AppKit
import MagicCore
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
    private var mt: MultitouchService?
    private var tap: EventTapService?
    private var executor: ActionExecutor?
    private let volume = VolumeController()
    private let hud = VolumeHUD()
    private var calibrators: [String: Calibrator] = [:]
    private var touchBar: TouchBarController?
    private var config = AppConfig.default
    private var thresholds = Thresholds.default
    private lazy var debug = UserDefaults(suiteName: "dev.magicapple.MagicApple")?.bool(forKey: "debugGestures") ?? false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--show-volume-hud") {
            hud.show(level: 0.5)
            hud.dumpPNG(URL(fileURLWithPath: "/tmp/hud.png"))
            hud.scheduleHide(after: 2.0)
        }

        let executor = ActionExecutor(config: { self.config }, volume: volume, hud: hud)
        executor.tabStepMM = { _ in self.thresholds[.tabStepMM] }
        executor.onCalibrationSignal = { [weak self] key, signal in
            guard let self, self.config.calibrationEnabled else { return }
            var c = self.calibrators[key] ?? Calibrator(thresholds: self.thresholds)
            if c.record(signal) {
                self.calibrators[key] = c
                self.thresholds = c.thresholds
                self.mt?.setThresholds(c.thresholds, for: key)
            }
        }
        self.executor = executor

        let mt = MultitouchService(
            config: { self.config },
            thresholds: { _ in self.thresholds },
            onEvents: { key, geo, events in executor.handle(deviceKey: key, geometry: geo, events: events) })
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
        if !tap.start() {
            logger.warning("Event tap not started — Accessibility permission required")
        }

        let tb = TouchBarController(widgets: config.touchBar)
        if tb.available {
            tb.present()
            self.touchBar = tb
        } else {
            logger.notice("Touch Bar unavailable on this machine")
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.executor?.cancelAll()
                KeySynth.releaseAllHeld()
            }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.touchBar?.refreshAfterWake()
            }
    }

    func applicationWillTerminate(_ notification: Notification) {
        executor?.cancelAll()
        KeySynth.releaseAllHeld()
        mt?.stop()
    }
}
