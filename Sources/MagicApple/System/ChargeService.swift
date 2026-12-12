import Foundation
import IOKit.ps
import MagicCore
import PrivateBridge
import UserNotifications
import os

/// UNUserNotificationCenter crashes without a bundle, so every entry point
/// is a no-op unless we're a packaged .app.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let chargeID = "dev.magicapple.MagicApple.charge"
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func requestAuth() {
        center?.delegate = self
        center?.requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// Same identifier per call site — the system replaces, not piles up.
    func post(id: String, title: String, body: String) {
        guard let center else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }
}

final class ChargeService {
    struct ChargeSnapshot {
        var onAC = false
        var inV: Double?
        var inW: Double?
        var systemW: Double?
        var adapterW: Double?
        var adapterV: Double?
        var batteryW: Double?      // inW − systemW: + charging, − draining
        var problem: ChargeProblem?
        var settling = false
        var sensorsOK = true
    }

    /// Latest values + event, always delivered on the main queue.
    var onUpdate: ((ChargeSnapshot, ChargeEvent?) -> Void)?
    var debugEnabled = false
    let notifier = Notifier()

    private var monitor = ChargeMonitor()
    private var timer: DispatchSourceTimer?
    private var psSource: CFRunLoopSource?
    private var onAC = false
    private var adapterW: Double?
    private var adapterV: Double?
    private var fast = false
    private var demo = false
    private var sensorsLogged = false
    private(set) var last = ChargeSnapshot()
    private let q = DispatchQueue(label: "dev.magicapple.MagicApple.charge", qos: .utility)
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "charge")

    func start() {
        notifier.requestAuth()
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        psSource = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<ChargeService>.fromOpaque(ctx).takeUnretainedValue().refreshPowerSource()
        }, ctx)?.takeRetainedValue()
        if let s = psSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .defaultMode)
        }
        refreshPowerSource()
    }

    func stop() {
        if let s = psSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .defaultMode) }
        psSource = nil
        q.sync {
            timer?.cancel()
            timer = nil
        }
    }

    /// 1 s sampling while the status menu is open, 5 s otherwise.
    func setFastSampling(_ on: Bool) {
        q.async { [self] in
            if fast != on {
                fast = on
                updateTimer()
            }
        }
    }

    // MARK: - power source

    /// AC state + advertised adapter W/V; called on the IOPS run-loop
    /// source (main). SMC ticks carry the live numbers — these only need
    /// refreshing when the power source changes.
    private func refreshPowerSource() {
        var onAC: Bool?
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue()
                        as? [String: Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            }
        }
        var w: Double?, v: Double?
        if let ad = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            w = (ad["Watts"] as? NSNumber)?.doubleValue
            v = (ad["AdapterVoltage"] as? NSNumber).map { $0.doubleValue / 1000 }
        }
        q.async { [self] in
            self.adapterW = w
            self.adapterV = v
            // nil when no internal-battery source was described — keep the
            // current state rather than flapping to "unplugged".
            if let onAC, onAC != self.onAC {
                self.onAC = onAC
                monitor = ChargeMonitor()
                if !onAC { publish(ChargeSnapshot(onAC: false), nil) }
            }
            updateTimer()
        }
    }

    private var timerInterval: Double = 0

    private func updateTimer() {
        let want = onAC && !demo
        let interval: Double = fast ? 1 : 5
        if want, timer == nil || timerInterval != interval {
            timer?.cancel()
            timerInterval = interval
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now(), repeating: interval,
                       leeway: interval > 1 ? .seconds(1) : .milliseconds(200))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        } else if !want, let t = timer {
            timer = nil
            t.cancel()
        }
    }

    private func tick() {
        guard !demo else { return }
        let p = PBSensorsPower()
        guard p.valid & 13 == 13 else {
            if !sensorsLogged {
                sensorsLogged = true
                logger.notice("charge: sensors unreadable (valid=\(p.valid))")
            }
            publish(ChargeSnapshot(onAC: onAC, sensorsOK: false), nil)
            return
        }
        feed(ChargeSample(t: Date().timeIntervalSince1970, onAC: true,
                          adapterW: adapterW, adapterV: adapterV,
                          inV: Double(p.dcInV), inW: Double(p.dcInW),
                          systemW: Double(p.systemW)))
    }

    private func feed(_ s: ChargeSample) {
        let ev = monitor.observe(s)
        var snap = ChargeSnapshot(onAC: s.onAC, inV: s.inV, inW: s.inW,
                                  systemW: s.systemW, adapterW: s.adapterW,
                                  adapterV: s.adapterV)
        snap.batteryW = s.inW.flatMap { w in s.systemW.map { w - $0 } }
        snap.problem = monitor.problem
        snap.settling = monitor.settling
        if let ev {
            switch ev {
            case .alert(let p):
                logger.notice("charge: alert \(Self.kindName(p), privacy: .public) in=\(Self.vfmt(s.inV), privacy: .public)V \(Self.wfmt(s.inW), privacy: .public)/\(Self.wfmt(s.adapterW), privacy: .public)W sys=\(Self.wfmt(s.systemW), privacy: .public)W")
            case .recovered:
                logger.notice("charge: recovered in=\(Self.vfmt(s.inV), privacy: .public)V \(Self.wfmt(s.inW), privacy: .public)/\(Self.wfmt(s.adapterW), privacy: .public)W")
            }
        } else if debugEnabled {
            logger.notice("charge: in=\(Self.vfmt(s.inV), privacy: .public)V \(Self.wfmt(s.inW), privacy: .public)/\(Self.wfmt(s.adapterW), privacy: .public)W sys=\(Self.wfmt(s.systemW), privacy: .public)W settling=\(snap.settling) problem=\(snap.problem.map(Self.kindName) ?? "-", privacy: .public)")
        }
        publish(snap, ev)
    }

    private func publish(_ s: ChargeSnapshot, _ ev: ChargeEvent?) {
        DispatchQueue.main.async { [self] in
            last = s
            onUpdate?(s, ev)
        }
    }

    // MARK: - demo seam

    /// Synthetic sample through the real observe→snapshot→publish path;
    /// real SMC ticks pause while injecting.
    func inject(_ s: ChargeSample) {
        q.async { [self] in
            if !demo {
                demo = true
                monitor = ChargeMonitor()
                updateTimer()
            }
            feed(s)
        }
    }

    func endDemo() {
        q.async { [self] in
            demo = false
            monitor = ChargeMonitor()
            updateTimer()
        }
    }

    // MARK: - presentation

    func menuLines() -> [String] {
        let s = last
        if !s.sensorsOK { return ["Sạc: không đọc được cảm biến"] }
        guard s.onAC else { return ["Sạc: không cắm"] }
        if s.settling { return ["Sạc: đang đo…"] }
        guard let w = s.inW, let v = s.inV else { return ["Sạc: đang đo…"] }
        let a = s.adapterW.map { Int($0.rounded()) }
        let live = "\(Self.vfmt(v)) V · \(Int(w.rounded()))/\(a.map(String.init) ?? "?") W"
        // instantaneous verdict; the confirmed problem lags it by 10–15 s
        let lowV = (s.adapterV ?? 0) >= 9 && v < 0.8 * (s.adapterV ?? 0)
        let ok = !lowV && (s.batteryW ?? 0) > -2
        var lines = [(s.problem != nil ? "⚠︎ " : "")
            + "Sạc: \(live) · pin \(battText(s)) W" + (ok ? " ✓" : " …")]
        if let p = s.problem { lines.append(ok ? "→ Đã về chuẩn, đang xác nhận…" : advice(p, s)) }
        return lines
    }

    func advice(_ p: ChargeProblem, _ s: ChargeSnapshot) -> String {
        switch p {
        case .lowVoltage:
            return "→ Sạc đang chạy \(Self.vfmt(s.inV)) V thay vì \(Self.vfmt(s.adapterV)) V: rút ra cắm lại, đổi cổng hoặc dây"
        case .underpowered:
            return "→ Sạc cấp thiếu: thử dây/củ sạc khác, bỏ hub"
        case .loadExceedsAdapter:
            return "→ Máy dùng \(Int((s.systemW ?? 0).rounded())) W, vượt sạc \(Int((s.adapterW ?? 0).rounded())) W: cần củ sạc mạnh hơn hoặc giảm tải"
        }
    }

    /// Touch Bar battery-widget cap while a problem is confirmed.
    func touchBarCap(_ s: ChargeSnapshot) -> String? {
        guard let p = s.problem else { return nil }
        switch p {
        case .lowVoltage: return "\(Int((s.inV ?? 0).rounded()))V ⚠︎"
        case .underpowered, .loadExceedsAdapter:
            return "\u{2212}\(Int((s.batteryW.map { -$0 } ?? 0).rounded()))W"
        }
    }

    func alertBody(_ s: ChargeSnapshot) -> String {
        guard let p = s.problem else { return "" }
        return advice(p, s) + " · " + liveText(s)
    }

    func recoveredBody(_ s: ChargeSnapshot) -> String {
        "\(liveText(s)) · pin đang sạc \(battText(s)) W"
    }

    private func liveText(_ s: ChargeSnapshot) -> String {
        let a = s.adapterW.map { "\(Int($0.rounded()))" } ?? "?"
        return "\(Self.vfmt(s.inV)) V · \(s.inW.map { String(Int($0.rounded())) } ?? "?")/\(a) W"
    }

    private func battText(_ s: ChargeSnapshot) -> String {
        guard let b = s.batteryW else { return "?" }
        let r = Int(b.rounded())
        return r >= 0 ? "+\(r)" : "\u{2212}\(-r)"
    }

    private static func vfmt(_ v: Double?) -> String {
        String(format: "%.1f", v ?? 0).replacingOccurrences(of: ".", with: ",")
    }

    private static func wfmt(_ w: Double?) -> String {
        guard let w else { return "?" }
        let s = String(format: "%.1f", w)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    private static func kindName(_ p: ChargeProblem) -> String {
        switch p {
        case .lowVoltage: return "lowVoltage"
        case .underpowered: return "underpowered"
        case .loadExceedsAdapter: return "loadExceedsAdapter"
        }
    }
}
