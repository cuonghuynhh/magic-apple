import AppKit
import MagicCore
import os

final class ActionExecutor {
    private let config: () -> AppConfig
    private let volume: VolumeController
    var eventTap: EventTapService?
    var tabStepMM: (String) -> Double = { _ in Thresholds.default[.tabStepMM] }
    var onCalibrationSignal: ((String, CalibrationSignal) -> Void)?

    private var scrubs: [String: (session: TabScrubSession, geometry: DeviceGeometry)] = [:]
    private var volTarget: [String: (gesture: VolumeGesture, value: Double)] = [:]
    private var volFrames = 0
    private var volMaxLatency = 0.0
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "volume")
    private lazy var debug = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")?.bool(forKey: "debugGestures") ?? false

    init(config: @escaping () -> AppConfig, volume: VolumeController) {
        self.config = config
        self.volume = volume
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
                    if let g = volume.beginGesture() {
                        volTarget[deviceKey] = (g, g.startVolume)
                        volFrames = 0
                        volMaxLatency = 0
                    }
                    if case .edgeSlide = trig { eventTap?.pointerClaimed() }
                }
                if actions(for: trig).contains(.tabScrub) {
                    scrubs[deviceKey] = (TabScrubSession(geometry: geometry, stepMM: tabStepMM(deviceKey)), geometry)
                    KeySynth.holdModifier(.control)
                }
            case .continuousChanged(let trig, let sample):
                if actions(for: trig).contains(.volumeSlider), let cur = volTarget[deviceKey] {
                    let next = VolumeMath.apply(current: cur.value, deltaYMM: sample.deltaMM.y,
                                                heightMM: geometry.heightMM)
                    volTarget[deviceKey] = (cur.gesture, next)
                    volume.setVolume(cur.gesture, next)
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
                if actions(for: trig).contains(.volumeSlider), let cur = volTarget.removeValue(forKey: deviceKey) {
                    volume.endGesture()
                    if debug {
                        let (sets, mean, max) = cur.gesture.setStats()
                        logger.notice("vol gesture: frames=\(self.volFrames) sets=\(sets) setMean=\(mean, format: .fixed(precision: 2))ms setMax=\(max, format: .fixed(precision: 2))ms maxLatency=\(self.volMaxLatency * 1000, format: .fixed(precision: 2))ms")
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
        volTarget.removeAll()
        volume.endGesture()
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
