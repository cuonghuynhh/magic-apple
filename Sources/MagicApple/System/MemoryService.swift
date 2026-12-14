import AppKit
import MagicCore
import UserNotifications
import os

/// Process name as shown to the user (raw names stay in `sudo killall`
/// and logs).
func memoryDisplayName(_ name: String) -> String {
    name.hasPrefix("com.apple.Virtua") ? "Docker/máy ảo" : name
}

/// Samples swap/pressure/top every 10 min and feeds MemoryMonitor, which
/// decides between "a macOS daemon is leaking → restart helps" and "a
/// workload is heavy → cut that app". Learns thresholds from real restart
/// outcomes. NEVER restarts the Mac — it only reminds with a checklist.
final class MemoryService {
    /// Latest assessment + event, delivered on the main queue.
    var onUpdate: ((MemoryAssessment, MemoryEvent?) -> Void)?
    /// "Xem chi tiết" / reminder fire → open the SwiftUI detail window.
    var onShowDetails: (() -> Void)?
    /// Shared with ChargeService — one UNUserNotificationCenter delegate.
    var notifier = Notifier() {
        didSet { notifier.onAction = { [weak self] a, c in self?.handleAction(a, c) } }
    }

    let model = MemoryModel()
    private var monitor = MemoryMonitor()
    private var timer: DispatchSourceTimer?
    private var reminderTimer: Timer?
    private var state = PersistedState()
    private var bootTime: Double = 0
    private var preShutdown: MemorySample?
    private var topFailed = false
    private var lastSample: MemorySample?
    private var demoDir: URL?
    private var dailyCache: [(day: String, swap: Double, leak: Double)] = []
    private var wasAlertedAt: Double = 0
    private var lastPredictedMB: Double?
    private let q = DispatchQueue(label: "dev.magicapple.MagicApple.mem", qos: .utility)
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "memory")

    private struct PersistedState: Codable {
        var lastBootTime: Double = 0
        var reminderAt: Double = 0
        var snoozeUntil: Double = 0
    }

    private struct DayStat: Codable {
        var maxSwap = 0.0, maxLeak = 0.0, maxUptimeDays = 0.0
    }

    private var dir: URL {
        demoDir ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MagicApple/memory")
    }

    // MARK: - lifecycle

    func start() {
        loadState()
        bootTime = Self.bootTime()
        reloadToday()
        if bootTime != state.lastBootTime && state.lastBootTime != 0 {
            logger.notice("memory: new boot, watching for post-restart sample")
        }
        state.lastBootTime = bootTime
        saveState()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
                self?.capturePreShutdown()
            }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.q.asyncAfter(deadline: .now() + 30) { self?.sample() }
            }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.q.async {
                    self?.monitor.resetTrends()
                    self?.logger.notice("memory: display change — trend history reset")
                }
            }

        notifier.onAction = { [weak self] a, c in self?.handleAction(a, c) }

        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 60, repeating: 600, leeway: .seconds(60))
        t.setEventHandler { [weak self] in self?.sample() }
        timer = t
        t.resume()
        rescheduleReminder()
    }

    func stop() {
        timer?.cancel(); timer = nil
        reminderTimer?.invalidate(); reminderTimer = nil
    }

    // MARK: - sampling

    private static func sysctlInt(_ name: String) -> Int32 {
        var v: Int32 = 0
        var s = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &s, nil, 0) == 0 ? v : 0
    }

    private static func bootTime() -> Double {
        var tv = timeval()
        var s = MemoryLayout<timeval>.size
        return sysctlbyname("kern.boottime", &tv, &s, nil, 0) == 0
            ? Double(tv.tv_sec) : 0
    }

    /// Runs a subprocess with a timeout; nil on timeout/failure.
    private func run(_ path: String, _ args: [String], timeout: Double = 5) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if p.isRunning { p.terminate(); return nil }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: d, encoding: .utf8)
    }

    private func sample() {
        guard demoDir == nil else { return }
        var u = xsw_usage()
        var s = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &u, &s, nil, 0) == 0 else { return }
        guard let out = run("/usr/bin/top",
                            ["-l", "1", "-o", "mem", "-n", "40",
                             "-stats", "pid,command,mem,cmprs,uid"]) else {
            if !topFailed {
                topFailed = true
                logger.notice("memory: top failed/timed out — sampler disabled")
            }
            return
        }
        feed(MemorySample(t: Date().timeIntervalSince1970, bootTime: bootTime,
                          swapUsedMB: Double(u.xsu_used) / 1048576,
                          pressureLevel: Int(Self.sysctlInt("kern.memorystatus_vm_pressure_level")),
                          procs: TopParser.parse(out)))
    }

    /// Everything below runs on `q` unless noted.
    private func feed(_ s: MemorySample) {
        lastSample = s
        let (a, ev) = monitor.observe(s)
        if case .alert = ev { monitor.learner.countAlert() }
        let top = a.topConsumer.map { "\(display($0.name)) \(Int($0.mb))MB" } ?? "-"
        let leaks = a.leaks.isEmpty ? "-" :
            a.leaks.map { "\($0.name) \(Int($0.sizeMB))MB" }.joined(separator: ",")
        logger.notice("memory: swap=\(Int(s.swapUsedMB))MB pressure=\(s.pressureLevel) top=\(top, privacy: .public) leaks=\(leaks, privacy: .public) rec=\(a.recommendation.kind, privacy: .public)")

        // restart ground truth: first sample after a new boot, taken in
        // [boot+10min, boot+2h], vs the pre-shutdown sample (<1h old)
        if let pre = preShutdown, s.t - s.bootTime >= 600, s.t - s.bootTime <= 7200 {
            preShutdown = nil
            let notes = monitor.learner.recordRestart(
                pre: pre, post: s, alertActiveBefore: wasAlerted(pre.t),
                predictedMB: lastPredictedMB,
                systemNames: Set(monitor.learner.watchlist.keys), t: s.t)
            let freed = pre.swapUsedMB - s.swapUsedMB
            logger.notice("memory: restart freed \(Int(freed))MB swap")
            for n in notes { logger.notice("memory: adapt \(n.text, privacy: .public)") }
            let watch = Set(monitor.learner.watchlist.keys)
            // trend leakers the restart actually flushed earn a watchlist seed
            let preByName = Dictionary(uniqueKeysWithValues: pre.procs.map { ($0.name, $0.cost) })
            for p in s.procs where p.isSystem(watchlist: watch) {
                if let preCost = preByName[p.name], preCost - p.cost >= 500,
                   monitor.learner.watchlist[p.name] == nil {
                    monitor.learner.adopt(p.name, healthyMB: p.cost)
                }
            }
            saveState()
        }

        appendHistory(s, assessment: a)
        saveLearner()
        let items = checklist()
        let daily = dailyCache
        DispatchQueue.main.async { [self] in
            updateModel(s, a, checklist: items, daily: daily)
            onUpdate?(a, ev)
            if let ev { handleEvent(ev, a, s) }
        }
    }

    private func wasAlerted(_ beforeT: Double) -> Bool {
        monitor.alertActive || beforeT - wasAlertedAt < 3600
    }

    // MARK: - alerts / notifications

    private func handleEvent(_ ev: MemoryEvent, _ a: MemoryAssessment, _ s: MemorySample) {
        switch ev {
        case .alert(let r):
            wasAlertedAt = s.t
            switch r {
            case .restart(let est):
                lastPredictedMB = est
                notifier.post(id: Notifier.memoryID,
                              title: "Mac đang bị rò rỉ bộ nhớ",
                              body: leakBody(a, s),
                              category: Notifier.memoryCategory)
            case .reduceApp(let name, let mb):
                notifier.post(id: Notifier.memoryID,
                              title: "Mac đang thiếu bộ nhớ",
                              body: "\(display(name)) đang dùng ~\(gb(mb)). Khởi động lại sẽ không giúp — hãy đóng bớt hoặc giảm bộ nhớ cho ứng dụng này.",
                              category: Notifier.memoryCategory)
            case .none: break
            }
            logger.notice("memory: alert \(r.kind, privacy: .public)")
        case .cleared:
            logger.notice("memory: cleared")
        }
    }

    private func leakBody(_ a: MemoryAssessment, _ s: MemorySample) -> String {
        var body = a.leaks.prefix(2).map { "\(display($0.name)) đang giữ ~\(gb($0.sizeMB))" }
            .joined(separator: "; ")
            + ". Đây là lỗi của macOS, không phải do bạn. Khởi động lại sẽ giải phóng ~\(gb(a.leakTotalMB))."
        let days = (s.t - s.bootTime) / 86400
        if days > 14 {
            body += " Máy đã chạy \(Int(days)) ngày chưa khởi động lại."
        }
        return body
    }

    private func handleAction(_ action: String, _ category: String) {
        guard category == Notifier.memoryCategory else { return }
        switch action {
        case Notifier.actionSnooze:
            q.async { [self] in
                let t = Date().timeIntervalSince1970
                state.snoozeUntil = t + 4 * 3600
                monitor.learner.recordSnooze(t: t, underPressure: monitor.last.underPressure)
                saveState(); saveLearner()
                logger.notice("memory: snoozed 4h")
            }
        case Notifier.actionTonight:
            scheduleTonightReminder()
        case Notifier.actionDetails, UNNotificationDefaultActionIdentifier:
            DispatchQueue.main.async { [weak self] in self?.onShowDetails?() }
        default: break
        }
    }

    // MARK: - tonight reminder

    /// "Hẹn restart tối nay" → 22:00 (or now+60min if already ≥21:30).
    /// Wall-clock timer; the checklist is computed at fire time.
    func scheduleTonightReminder() {
        var fire = Calendar.current.date(
            bySettingHour: 22, minute: 0, second: 0, of: Date())!
        if Date() >= Calendar.current.date(
            bySettingHour: 21, minute: 30, second: 0, of: Date())! {
            fire = Date().addingTimeInterval(3600)
        }
        q.async { [self] in
            state.reminderAt = fire.timeIntervalSince1970
            saveState()
            DispatchQueue.main.async { self.rescheduleReminder() }
        }
    }

    private func rescheduleReminder() {
        reminderTimer?.invalidate()
        guard state.reminderAt > Date().timeIntervalSince1970 else { return }
        let t = Timer(fire: Date(timeIntervalSince1970: state.reminderAt),
                      interval: 0, repeats: false) { [weak self] _ in
            self?.fireReminder()
        }
        reminderTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func fireReminder() {
        q.async { [self] in
            state.reminderAt = 0
            saveState()
            let items = checklist()
            DispatchQueue.main.async { [self] in
                model.checklist = items
                notifier.post(id: Notifier.memoryID,
                              title: "Đến giờ khởi động lại",
                              body: items.first ?? "",
                              category: Notifier.memoryCategory)
                onShowDetails?()
            }
        }
    }

    // MARK: - checklist

    /// What to finish/close before restarting — live processes + sleep
    /// assertions + Time Machine. Plain Vietnamese, no jargon. Runs on `q`.
    func checklist() -> [String] {
        var items: [String] = []
        let names = Set((lastSample?.procs ?? []).map { $0.name })
        let vms = names.contains {
            $0.contains("Virtua") || $0.lowercased().contains("qemu")
                || $0.contains("UTM") || $0.contains("Parallels")
                || $0.contains("VirtualBox") || $0.contains("Docker")
        }
        if vms {
            items.append("Docker/máy ảo đang chạy — lưu việc trong container trước")
        }
        let builds = names.filter {
            ["swift-build", "swift-frontend", "xcodebuild", "clang", "cargo",
             "rustc", "go", "gradle", "java"].contains($0)
        }.sorted()
        if !builds.isEmpty {
            items.append("Bản dịch/kiểm thử đang chạy (\(builds.prefix(3).joined(separator: ", "))) — đợi xong hoặc dừng")
        }
        let agents = names.filter {
            ["claude", "devin", "codex", "aider"].contains($0)
        }.sorted()
        if !agents.isEmpty {
            items.append("Trợ lý AI đang làm việc (\(agents.prefix(3).joined(separator: ", "))) — đợi xong hoặc dừng")
        }
        let holders = sleepAssertionHolders()
        if !holders.isEmpty {
            items.append("\(holders.count) tác vụ đang giữ máy thức (\(holders.prefix(3).joined(separator: ", "))) — đợi xong hoặc dừng")
        }
        if timeMachineRunning() {
            items.append("Time Machine đang sao lưu — đợi xong")
        }
        if items.isEmpty {
            items.append("Không thấy tác vụ dài nào đang chạy.")
        }
        items.append("Lưu các file đang mở, rồi chọn menu Apple › Khởi động lại…")
        return items
    }

    /// `pmset -g assertions` → names holding PreventUserIdleSystemSleep /
    /// PreventSystemSleep (minus system noise and ourselves).
    private func sleepAssertionHolders() -> [String] {
        guard let out = run("/usr/bin/pmset", ["-g", "assertions"]) else { return [] }
        let ignored: Set<String> = ["powerd", "coreaudiod", "bluetoothd",
                                    "WindowServer", "MagicApple", "sharingd"]
        var holders: [String] = []
        for line in out.split(separator: "\n") {
            guard line.contains("PreventUserIdleSystemSleep")
                    || line.contains("PreventSystemSleep"),
                  let r = line.range(of: #"pid \d+\((.+?)\)"#,
                                     options: .regularExpression)
            else { continue }
            let name = String(line[r])
                .replacingOccurrences(of: #"^pid \d+\("#, with: "",
                                      options: .regularExpression)
                .replacingOccurrences(of: #"\)$"#, with: "",
                                      options: .regularExpression)
            if !ignored.contains(name) { holders.append(name) }
        }
        var seen = Set<String>()
        return holders.filter { seen.insert($0).inserted }
    }

    private func timeMachineRunning() -> Bool {
        (run("/usr/bin/tmutil", ["status"]) ?? "")
            .contains("Running = 1")
    }

    // MARK: - persistence

    private func loadState() {
        if let d = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
           let s = try? JSONDecoder().decode(PersistedState.self, from: d) {
            state = s
        }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("learner.json")),
           let l = try? JSONDecoder().decode(MemoryLearner.self, from: d) {
            monitor.learner = l
        }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("daily.json")),
           let days = try? JSONDecoder().decode([String: DayStat].self, from: d) {
            dailyCache = days.map { (day: $0.key, swap: $0.value.maxSwap,
                                    leak: $0.value.maxLeak) }
                .sorted { $0.day < $1.day }
        }
    }

    private func saveState() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(state) {
            try? d.write(to: dir.appendingPathComponent("state.json"))
        }
    }

    private func saveLearner() {
        if let d = try? JSONEncoder().encode(monitor.learner) {
            try? d.write(to: dir.appendingPathComponent("learner.json"))
        }
    }

    /// willPowerOff → grab one last sample as restart ground truth.
    private func capturePreShutdown() {
        var u = xsw_usage()
        var s = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &u, &s, nil, 0) == 0,
              let out = run("/usr/bin/top",
                            ["-l", "1", "-o", "mem", "-n", "40",
                             "-stats", "pid,command,mem,cmprs,uid"]) else { return }
        let sample = MemorySample(t: Date().timeIntervalSince1970, bootTime: bootTime,
                                  swapUsedMB: Double(u.xsu_used) / 1048576,
                                  pressureLevel: Int(Self.sysctlInt("kern.memorystatus_vm_pressure_level")),
                                  procs: TopParser.parse(out))
        if let d = try? JSONEncoder().encode(StorableSample(sample)) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? d.write(to: dir.appendingPathComponent("pre-shutdown.json"))
        }
    }

    private struct StorableSample: Codable {
        var t, bootTime, swapUsedMB: Double
        var pressureLevel: Int
        var procs: [ProcSample]
        init(_ s: MemorySample) {
            t = s.t; bootTime = s.bootTime; swapUsedMB = s.swapUsedMB
            pressureLevel = s.pressureLevel; procs = s.procs
        }
        var sample: MemorySample {
            MemorySample(t: t, bootTime: bootTime, swapUsedMB: swapUsedMB,
                         pressureLevel: pressureLevel, procs: procs)
        }
    }

    /// Today's samples for the 6 h trend window + a fresh boot's
    /// pre-shutdown sample for the restart measurement.
    private func reloadToday() {
        if let d = try? Data(contentsOf: dir.appendingPathComponent("pre-shutdown.json")),
           let pre = try? JSONDecoder().decode(StorableSample.self, from: d).sample,
           pre.bootTime == state.lastBootTime, state.lastBootTime != 0,
           bootTime - pre.t < 3600 {
            preShutdown = pre
            try? FileManager.default.removeItem(
                at: dir.appendingPathComponent("pre-shutdown.json"))
        }
        let f = dir.appendingPathComponent(
            "samples-\(dayStr(Date().timeIntervalSince1970)).jsonl")
        guard let text = try? String(contentsOf: f, encoding: .utf8) else { return }
        let dec = JSONDecoder()
        for line in text.split(separator: "\n") {
            if let d = line.data(using: .utf8),
               let s = try? dec.decode(StorableSample.self, from: d),
               s.bootTime == bootTime {
                _ = monitor.observe(s.sample)
            }
        }
    }

    private func appendHistory(_ s: MemorySample, assessment a: MemoryAssessment) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let watch = Set(monitor.learner.watchlist.keys)
        let keep = s.procs.sorted { $0.cost > $1.cost }
        var stored = StorableSample(s)
        stored.procs = Array(keep.prefix(10))
            + keep.dropFirst(10).filter {
                (watch.contains($0.name) || $0.isSystem(watchlist: watch)) && $0.cost > 100
            }
        if let d = try? JSONEncoder().encode(stored),
           let line = String(data: d, encoding: .utf8) {
            let f = dir.appendingPathComponent("samples-\(dayStr(s.t)).jsonl")
            if let h = try? FileHandle(forWritingTo: f) {
                h.seekToEndOfFile()
                h.write((line + "\n").data(using: .utf8)!)
                try? h.close()
            } else {
                try? (line + "\n").write(to: f, atomically: true, encoding: .utf8)
            }
        }
        updateDaily(s, a)
    }

    /// Per-day rollup kept 180 days; sample files kept 14 days.
    private func updateDaily(_ s: MemorySample, _ a: MemoryAssessment) {
        let f = dir.appendingPathComponent("daily.json")
        var days = (try? JSONDecoder().decode(
            [String: DayStat].self,
            from: (try? Data(contentsOf: f)) ?? Data())) ?? [:]
        let key = dayStr(s.t)
        var d = days[key] ?? DayStat()
        d.maxSwap = max(d.maxSwap, s.swapUsedMB)
        d.maxLeak = max(d.maxLeak, a.leakTotalMB)
        d.maxUptimeDays = max(d.maxUptimeDays, (s.t - s.bootTime) / 86400)
        days[key] = d
        days = days.filter { $0.key >= dayStr(s.t - 180 * 86400) }
        if let data = try? JSONEncoder().encode(days) { try? data.write(to: f) }
        dailyCache = days.map { (day: $0.key, swap: $0.value.maxSwap,
                                leak: $0.value.maxLeak) }
            .sorted { $0.day < $1.day }
        if let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            let cutoff = "samples-\(dayStr(s.t - 14 * 86400))"
            for name in files where name.hasPrefix("samples-") && name < cutoff {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    // MARK: - model / text

    private func updateModel(_ s: MemorySample, _ a: MemoryAssessment,
                             checklist: [String],
                             daily: [(day: String, swap: Double, leak: Double)]) {
        model.swapMB = s.swapUsedMB
        model.pressure = s.pressureLevel
        model.assessment = a
        model.uptimeDays = (s.t - s.bootTime) / 86400
        model.topConsumers = s.procs.sorted { $0.cost > $1.cost }
            .prefix(5).map { (display($0.name), $0.cost) }
        model.checklist = checklist
        model.daily = daily
        model.restartNotes = restartLines()
        model.adaptations = monitor.learner.adaptations.map(\.text)
        model.scorecardText = scorecardLine()
    }

    /// "4 cảnh báo, 1 lần bạn restart, đúng 1/1, trung bình giải phóng 24 GB"
    private func scorecardLine() -> String {
        let sc = monitor.learner.scorecard
        let attempts = sc.truePositives + sc.falsePositives
        return sc.alerts == 0
            ? "Chưa có cảnh báo nào."
            : "\(sc.alerts) cảnh báo, \(sc.restartsAfterAlert) lần bạn restart, đúng \(sc.truePositives)/\(attempts), trung bình giải phóng \(gb(sc.avgFreedGB * 1024))"
    }

    /// "12/12: giải phóng 22,1 GB swap (fseventsd 24,4 GB → 40 MB)"
    private func restartLines() -> [String] {
        monitor.learner.restarts.suffix(5).reversed().map { r in
            var line = "\(dayMonth(r.t)): giải phóng \(gb(max(0, r.freedSwapMB))) swap"
            if let name = r.procName {
                line += " (\(display(name)) \(gb(r.procPreMB)) → \(gb(r.procPostMB)))"
            }
            return line
        }
    }

    private func dayMonth(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd/MM"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    /// Menu line under the charge lines.
    func menuLines() -> [String] {
        guard let s = lastSample else { return [] }
        let a = monitor.last
        var lines = ["RAM: swap \(gb(s.swapUsedMB)) · áp lực: \(pressureWord(s.pressureLevel)) · lớn nhất: \(a.topConsumer.map { "\(display($0.name)) \(gb($0.mb))" } ?? "-")"]
        if let l = a.leaks.first {
            lines.append("⚠︎ Rò rỉ: \(display(l.name)) \(gb(l.sizeMB)) — khởi động lại giải phóng ~\(gb(a.leakTotalMB))")
        }
        return lines
    }

    func display(_ name: String) -> String {
        memoryDisplayName(name)
    }

    private func pressureWord(_ l: Int) -> String {
        switch l {
        case 4: return "rất cao"
        case 2, 3: return "cao"
        default: return "bình thường"
        }
    }

    private func gb(_ mb: Double) -> String {
        let g = mb / 1024
        return g >= 1
            ? String(format: "%.1f", g).replacingOccurrences(of: ".", with: ",") + " GB"
            : "\(Int(mb)) MB"
    }

    private func dayStr(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    // MARK: - demo seam

    /// `--memory-demo`: a throwaway dir keeps the real learner/history safe.
    func enableDemo(_ dir: URL) {
        demoDir = dir
        monitor = MemoryMonitor()
        state = PersistedState()
        bootTime = Date().timeIntervalSince1970
    }

    func inject(_ s: MemorySample) {
        q.async { [self] in feed(s) }
    }

    func recordDemoRestart(pre: MemorySample, post: MemorySample,
                           alertActive: Bool, predicted: Double?) {
        q.async { [self] in
            let notes = monitor.learner.recordRestart(
                pre: pre, post: post, alertActiveBefore: alertActive,
                predictedMB: predicted,
                systemNames: Set(monitor.learner.watchlist.keys), t: post.t)
            for n in notes { logger.notice("memory: adapt \(n.text, privacy: .public)") }
            DispatchQueue.main.async { [self] in
                model.adaptations = monitor.learner.adaptations.map(\.text)
                model.restartNotes = restartLines()
                model.scorecardText = scorecardLine()
            }
        }
    }
}
