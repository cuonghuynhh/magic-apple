import AppKit
import MagicCore
import os

final class ActionExecutor {
    private let config: () -> AppConfig
    var eventTap: EventTapService?
    var tabStepMM: (String) -> Double = { _ in Thresholds.default[.tabStepMM] }
    var onCalibrationSignal: ((String, CalibrationSignal) -> Void)?

    private var scrubs: [String: (session: TabScrubSession, geometry: DeviceGeometry)] = [:]
    private var vols: [String: (drv: VolumeDriver, t: Double, speedEMA: Double, lastTs: Double,
                                gainBase: Double, gainMax: Double)] = [:]
    private var gestureActions: [String: [Action]] = [:]
    private var volFrames = 0
    private var volMaxLatency = 0.0
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "volume")
    private lazy var debug = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")?.bool(forKey: "debugGestures") ?? false

    init(config: @escaping () -> AppConfig) {
        self.config = config
    }

    /// `mtOffset` converts sample timestamps (MT clock) to CACurrentMediaTime.
    func handle(deviceKey: String, geometry: DeviceGeometry, events: [GestureEvent], mtOffset: Double = 0) {
        for e in events {
            switch e {
            case .discrete(let trig):
                for a in actions(for: trig) { run(a) }
                onCalibrationSignal?(deviceKey, .fired(trig, at: CACurrentMediaTime()))
            case .nearMiss(let trig, let key):
                onCalibrationSignal?(deviceKey, .nearMiss(trig, key, at: CACurrentMediaTime()))
            case .continuousBegan(let trig):
                let acts = actions(for: trig)
                gestureActions[deviceKey] = acts
                if acts.contains(.volumeSlider) {
                    let cfg = config()
                    if let drv = VolumeDriver(tracing: debug) {
                        vols[deviceKey] = (drv, drv.currentTarget, 0, 0, cfg.volumeGain, cfg.volumeMaxGain)
                    }
                    volFrames = 0
                    volMaxLatency = 0
                    if case .edgeSlide = trig { eventTap?.pointerClaimed() }
                }
                if acts.contains(.tabScrub) {
                    scrubs[deviceKey] = (TabScrubSession(geometry: geometry, stepMM: tabStepMM(deviceKey)), geometry)
                    KeySynth.holdModifier(.control)
                }
            case .continuousChanged(_, let sample):
                if gestureActions[deviceKey]?.contains(.volumeSlider) == true, var v = vols[deviceKey] {
                    let rawDt = sample.timestamp - v.lastTs
                    if v.lastTs > 0, rawDt > 0 {
                        let inst = abs(sample.deltaMM.y) / max(rawDt, 0.004)
                        v.speedEMA = v.speedEMA == 0 ? inst : 0.3 * inst + 0.7 * v.speedEMA
                    }
                    v.lastTs = sample.timestamp
                    let g = VolumeMath.gain(speedMMPerS: v.speedEMA, base: v.gainBase, max: v.gainMax)
                    v.t = VolumeMath.apply(current: v.t, deltaYMM: sample.deltaMM.y, heightMM: geometry.heightMM, sensitivity: g)
                    v.drv.feed(v.t, deltaY: sample.deltaMM.y)
                    vols[deviceKey] = v
                    if debug {
                        volFrames += 1
                        let lat = CACurrentMediaTime() - (sample.timestamp - mtOffset)
                        volMaxLatency = max(volMaxLatency, lat)
                    }
                }
                if var s = scrubs[deviceKey] {
                    let steps = s.session.feed(sample)
                    if steps != 0 {
                        for _ in 0..<abs(steps) { KeySynth.tabKey(backwards: steps < 0) }
                    }
                    scrubs[deviceKey] = s
                }
            case .continuousEnded(let trig):
                let acts = gestureActions.removeValue(forKey: deviceKey) ?? actions(for: trig)
                if acts.contains(.volumeSlider), let v = vols.removeValue(forKey: deviceKey) {
                    let frames = volFrames, dbg = debug
                    v.drv.end(v.t) { [logger] in
                        guard dbg else { return }
                        let st = VolumeDriver.lastStats
                        logger.notice("vol gesture: frames=\(frames) coarse=\(st.coarse) fine=\(st.fine) reversals=\(st.reversals) keysTimedOut=\(st.timeouts) catchUpMs=\(st.catchUpMs, format: .fixed(precision: 0))")
                    }
                }
                if acts.contains(.tabScrub), let s = scrubs.removeValue(forKey: deviceKey) {
                    KeySynth.releaseAllHeld()
                    onCalibrationSignal?(deviceKey, .scrubEnded(netSteps: s.session.netSteps, at: CACurrentMediaTime()))
                }
            case .holdPointer:
                eventTap?.holdPointer()
            case .releasePointer(let replay):
                eventTap?.releasePointer(replay: replay)
            }
        }
    }

    func cancelAll() {
        scrubs.removeAll()
        vols.removeAll()
        gestureActions.removeAll()
        KeySynth.releaseAllHeld()
    }

    private func actions(for trig: Trigger) -> [Action] {
        config().bindings.first(where: { $0.trigger == trig && $0.enabled })?.actions ?? []
    }

    private func run(_ a: Action) {
        switch a {
        case .middleClick:
            KeySynth.middleClick()
        case .keyShortcut(let s):
            KeySynth.press(s)
        case .openApp(let bundleID):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let conf = NSWorkspace.OpenConfiguration()
                conf.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: conf) { _, _ in }
            }
        case .volumeSlider, .tabScrub:
            break
        }
    }
}
