import AppKit
import MagicCore

final class ActionExecutor {
    private let config: () -> AppConfig
    private let volume: VolumeController
    private let hud: VolumeHUD
    var eventTap: EventTapService?
    var tabStepMM: (String) -> Double = { _ in Thresholds.default[.tabStepMM] }
    var onCalibrationSignal: ((String, CalibrationSignal) -> Void)?

    private var scrubs: [String: (session: TabScrubSession, geometry: DeviceGeometry)] = [:]
    private var edgeActive: Set<String> = []

    init(config: @escaping () -> AppConfig, volume: VolumeController, hud: VolumeHUD) {
        self.config = config
        self.volume = volume
        self.hud = hud
    }

    func handle(deviceKey: String, geometry: DeviceGeometry, events: [GestureEvent]) {
        for e in events {
            switch e {
            case .discrete(let trig):
                for a in actions(for: trig) { run(a) }
                onCalibrationSignal?(deviceKey, .fired(trig, at: CACurrentMediaTime()))
            case .nearMiss(let trig, let key):
                onCalibrationSignal?(deviceKey, .nearMiss(trig, key, at: CACurrentMediaTime()))
            case .continuousBegan(let trig):
                if actions(for: trig).contains(.volumeSlider) {
                    if volume.isMuted { volume.unmute() }
                    edgeActive.insert(deviceKey)
                    hud.show(level: volume.volume)
                }
                if actions(for: trig).contains(.tabScrub) {
                    scrubs[deviceKey] = (TabScrubSession(geometry: geometry, stepMM: tabStepMM(deviceKey)), geometry)
                    KeySynth.holdModifier(.control)
                }
            case .continuousChanged(let trig, let sample):
                if actions(for: trig).contains(.volumeSlider) {
                    let cur = volume.volume ?? 0
                    let v = VolumeMath.apply(current: cur, deltaYMM: sample.deltaMM.y,
                                             heightMM: geometry.heightMM)
                    volume.set(v)
                    hud.show(level: volume.volume)
                }
                if var s = scrubs[deviceKey] {
                    let steps = s.session.feed(sample)
                    if steps != 0 {
                        for _ in 0..<abs(steps) { KeySynth.tabKey(backwards: steps < 0) }
                    }
                    scrubs[deviceKey] = s
                }
            case .continuousEnded(let trig):
                if actions(for: trig).contains(.volumeSlider), edgeActive.remove(deviceKey) != nil {
                    hud.scheduleHide()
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
        for (_, s) in scrubs {
            onCalibrationSignal?("", .scrubEnded(netSteps: s.session.netSteps, at: CACurrentMediaTime()))
        }
        scrubs.removeAll()
        edgeActive.removeAll()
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
