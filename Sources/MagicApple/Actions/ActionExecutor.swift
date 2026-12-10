import AppKit
import MagicCore
import os

final class ActionExecutor {
    private let config: () -> AppConfig
    var eventTap: EventTapService?
    var tabStepMM: (String) -> Double = { _ in Thresholds.default[.tabStepMM] }
    var onCalibrationSignal: ((String, CalibrationSignal) -> Void)?

    private var scrubs: [String: (session: TabScrubSession, geometry: DeviceGeometry)] = [:]
    private var vols: [String: (eng: VolumeHybrid, t: Double)] = [:]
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
                if actions(for: trig).contains(.volumeSlider) {
                    if let eng = VolumeHybrid() {
                        vols[deviceKey] = (eng, eng.currentTarget)
                    }
                    volFrames = 0
                    volMaxLatency = 0
                    if case .edgeSlide = trig { eventTap?.pointerClaimed() }
                }
                if actions(for: trig).contains(.tabScrub) {
                    scrubs[deviceKey] = (TabScrubSession(geometry: geometry, stepMM: tabStepMM(deviceKey)), geometry)
                    KeySynth.holdModifier(.control)
                }
            case .continuousChanged(let trig, let sample):
                if actions(for: trig).contains(.volumeSlider), var v = vols[deviceKey] {
                    v.t = VolumeMath.apply(current: v.t, deltaYMM: sample.deltaMM.y, heightMM: geometry.heightMM)
                    v.eng.feed(v.t)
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
                if actions(for: trig).contains(.volumeSlider), let v = vols.removeValue(forKey: deviceKey) {
                    let frames = volFrames, maxLat = volMaxLatency, dbg = debug
                    v.eng.end(v.t) { [weak eng = v.eng, logger] in
                        guard dbg, let eng else { return }
                        logger.notice("vol gesture: frames=\(frames) audioSets=\(eng.audioSets) hudKeys=\(eng.hudKeys) maxSettleMs=\(eng.maxSettleMs * 1000, format: .fixed(precision: 1)) maxLatency=\(maxLat * 1000, format: .fixed(precision: 2))ms")
                    }
                }
                if actions(for: trig).contains(.tabScrub), let s = scrubs.removeValue(forKey: deviceKey) {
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
