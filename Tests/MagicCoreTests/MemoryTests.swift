import Testing
@testable import MagicCore

@Suite struct TopParserTests {
    let header = """
        Processes: 512 total, 3 running, 509 sleeping, 2201 threads
        Load Avg: 1.92, 1.85, 1.79  CPU usage: 8.1% user, 12.3% sys
        Networks: packets: 8133760/1704M in, 7944414/1777M out.

        PID    COMMAND          MEM   CMPRS UID
        """

    @Test func parsesRealLines() {
        let text = header + "\n" + """
            3912   com.apple.Virtua 6705M 8043M 502
            48989  dotnet           1079M 795M  502
            22415  Zalo Helper (GPU 409M  115M  502
            421    WindowServer     313M  127M  88
            250    fseventsd        25000M 22000M 0

            """
        let procs = TopParser.parse(text)
        #expect(procs.count == 5)
        #expect(procs[0].name == "com.apple.Virtua")
        #expect(procs[0].memMB == 6705 && procs[0].cmprsMB == 8043)
        #expect(procs[0].uid == 502)
        #expect(procs[2].name == "Zalo Helper (GPU")
        #expect(procs[3].uid == 88)
        #expect(procs[4].name == "fseventsd" && procs[4].uid == 0)
        #expect(procs[4].cost == 25000)
    }

    @Test func unitsAndSuffixes() {
        let procs = TopParser.parse("""
            1   a  512K   2G    0
            2   b  700B   1.5G+ 0
            3   c  300M-  40M   0
            """)
        #expect(procs[0].memMB == 0.5 && procs[0].cmprsMB == 2048)
        #expect(procs[1].memMB < 0.001 && procs[1].cmprsMB == 1536)
        #expect(procs[2].memMB == 300 && procs[2].cmprsMB == 40)
    }

    /// MEM already counts compressed/swapped pages — a Docker VM at
    /// 8090M MEM + 12G CMPRS costs 8090, not 20.9 GB.
    @Test func costIsMemOnly() {
        #expect(ProcSample(pid: 1, name: "com.apple.Virtua",
                           memMB: 8090, cmprsMB: 12288, uid: 502).cost == 8090)
    }

    @Test func noUidColumn() {
        let procs = TopParser.parse("""
            421    WindowServer     313M  127M
            """)
        #expect(procs.count == 1 && procs[0].uid == nil)
    }

    @Test func junkLinesSkipped() {
        #expect(TopParser.parse(header).isEmpty)
        #expect(TopParser.parse("").isEmpty)
    }
}

@Suite struct MemoryMonitorTests {
    private func proc(_ name: String, _ mem: Double, _ cmprs: Double,
                      _ uid: Int32 = 0) -> ProcSample {
        ProcSample(pid: 1, name: name, memMB: mem, cmprsMB: cmprs, uid: uid)
    }
    private func sample(_ t: Double, swap: Double = 3000, pressure: Int = 1,
                        _ procs: [ProcSample]) -> MemorySample {
        MemorySample(t: t, bootTime: 0, swapUsedMB: swap,
                     pressureLevel: pressure, procs: procs)
    }

    /// Today's real numbers: Docker VM is legit workload. Pressure 2 is
    /// NORMAL on a busy 16 GB Mac — even 2 h of it must not alert.
    @Test func workloadIsNotALeak() {
        var m = MemoryMonitor()
        var evs: [MemoryEvent] = []
        var a = MemoryAssessment()
        for i in 0...12 {  // 2 h of pressure 2
            let (asmt, ev) = m.observe(sample(Double(i) * 600, pressure: 2, [
                proc("com.apple.Virtua", 15259, 8554, 502),
                proc("WindowServer", 313, 127, 88),
            ]))
            a = asmt
            if let ev { evs.append(ev) }
        }
        #expect(!a.underPressure)
        #expect(a.leaks.isEmpty)
        #expect(evs.isEmpty)
    }

    /// STRONG pressure for 30 min → point at the top user app (and swap
    /// >8 GB sustained counts the same).
    @Test func strongPressureReduceApp() {
        var m = MemoryMonitor()
        var evs: [MemoryEvent] = []
        for i in 0...5 {
            let (_, ev) = m.observe(sample(Double(i) * 600, pressure: 4, [
                proc("com.apple.Virtua", 15259, 8554, 502),
            ]))
            if let ev { evs.append(ev) }
        }
        #expect(evs.contains(.alert(.reduceApp(name: "com.apple.Virtua", mb: 15259))))

        m = MemoryMonitor()
        evs = []
        for i in 0...5 {
            let (_, ev) = m.observe(sample(Double(i) * 600, swap: 9000, pressure: 1, [
                proc("com.apple.Virtua", 15259, 8554, 502),
            ]))
            if let ev { evs.append(ev) }
        }
        #expect(evs.contains(.alert(.reduceApp(name: "com.apple.Virtua", mb: 15259))))
    }

    /// The incident: fseventsd holding ~25 GB → restart, est ≈ 25 GB.
    @Test func fseventsdLeakRecommendsRestart() {
        var m = MemoryMonitor()
        var evs: [MemoryEvent] = []
        for i in 0...2 {
            let (_, ev) = m.observe(sample(Double(i) * 600, [
                proc("fseventsd", 25000, 22000),
            ]))
            if let ev { evs.append(ev) }
        }
        #expect(evs == [.alert(.restart(estimatedFreeMB: 25000))])
        #expect(m.last.leaks.first?.reason == .threshold)
    }

    /// 150 MB/h for 6 h on an unlisted daemon (under the 4096 default)
    /// is a trend leak; a noisy series and a growing user app are not.
    @Test func trendDetection() {
        var m = MemoryMonitor()
        var a = MemoryAssessment()
        for i in 0...37 {  // every 10 min for ~6 h
            let t = Double(i) * 600
            (a, _) = m.observe(sample(t, [
                proc("somesystemd", 600 + 150 * (t / 3600), 0),
            ]))
        }
        #expect(a.leaks.count == 1)
        if case .trend(let s)? = a.leaks.first?.reason {
            #expect(abs(s - 150) < 1)
        } else { Issue.record("expected trend") }

        m = MemoryMonitor()
        for i in 0...37 {
            let t = Double(i) * 600
            (a, _) = m.observe(sample(t, [
                proc("somesystemd", 2000 + (i % 2 == 0 ? 400 : 100), 0),
            ]))
        }
        #expect(a.leaks.isEmpty)

        m = MemoryMonitor()
        for i in 0...37 {
            let t = Double(i) * 600
            (a, _) = m.observe(sample(t, [
                proc("MyApp", 600 + 150 * (t / 3600), 0, 502),
            ]))
        }
        #expect(a.leaks.isEmpty)
    }

    /// Today's real WindowServer shape: 8 h at 865 MB on boot A, then a
    /// reboot + new displays: 1200→1850 over 2 h, then flat ~1.8 GB.
    /// A step across boots / warm-up, not a leak.
    @Test func rebootStepIsNotALeak() {
        var m = MemoryMonitor()
        var a = MemoryAssessment()
        for i in 0..<48 {  // 8 h on boot A
            let t = Double(i) * 600
            (a, _) = m.observe(MemorySample(t: t, bootTime: 0, swapUsedMB: 3000,
                pressureLevel: 1, procs: [proc("WindowServer", 865, 305, 88)]))
        }
        let bootB = 90000.0
        for i in 0..<37 {  // boot B: 2 h ramp to 1850, then ~4 h flat
            let t = bootB + Double(i) * 600
            let h = Double(i) * 600 / 3600
            let cost = h <= 2 ? 1200 + 650 * (h / 2) : 1850
            (a, _) = m.observe(MemorySample(t: t, bootTime: bootB, swapUsedMB: 3000,
                pressureLevel: 1, procs: [proc("WindowServer", cost, 0, 88)]))
        }
        #expect(a.leaks.isEmpty)
    }

    /// A real leak: same boot, steady +150 MB/h for 6 h starting 3 h
    /// after boot → trend leak.
    @Test func sustainedClimbAfterWarmupIsALeak() {
        var m = MemoryMonitor()
        var a = MemoryAssessment()
        for i in 0...37 {
            let t = 10800 + Double(i) * 600
            (a, _) = m.observe(MemorySample(t: t, bootTime: 0, swapUsedMB: 3000,
                pressureLevel: 1, procs: [proc("somesystemd", 600 + 150 * ((t - 10800) / 3600), 0)]))
        }
        #expect(a.leaks.count == 1)
        if case .trend? = a.leaks.first?.reason {} else { Issue.record("expected trend") }
    }

    /// Step up then flat within ONE boot: growth ≥500 and overall slope
    /// can look fine, but the flat second half disqualifies it.
    @Test func stepThenFlatSameBootIsNotALeak() {
        var m = MemoryMonitor()
        var a = MemoryAssessment()
        for i in 0...37 {
            let t = 10800 + Double(i) * 600
            let cost = i < 18 ? 1000.0 : 2000.0
            (a, _) = m.observe(MemorySample(t: t, bootTime: 0, swapUsedMB: 3000,
                pressureLevel: 1, procs: [proc("somesystemd", cost, 0)]))
        }
        #expect(a.leaks.isEmpty)
    }

    /// Steep growth inside the first 2 h of a boot is warm-up noise.
    @Test func warmupGrowthIsNotALeak() {
        var m = MemoryMonitor()
        var a = MemoryAssessment()
        for i in 0...11 {  // 2 h, +300 MB/h — steeper than any real leak rule
            let t = Double(i) * 600
            (a, _) = m.observe(MemorySample(t: t, bootTime: 0, swapUsedMB: 3000,
                pressureLevel: 1, procs: [proc("somesystemd", 400 + 300 * (t / 3600), 0)]))
        }
        #expect(a.leaks.isEmpty)
    }

    /// resetTrends (display change) wipes the window — a would-be leak
    /// stops qualifying until 6 h of new history accumulates.
    @Test func resetTrendsClearsWouldBeLeak() {
        var m = MemoryMonitor()
        var a = MemoryAssessment()
        for i in 0...37 {
            let t = 10800 + Double(i) * 600
            (a, _) = m.observe(MemorySample(t: t, bootTime: 0, swapUsedMB: 3000,
                pressureLevel: 1, procs: [proc("somesystemd", 600 + 150 * ((t - 10800) / 3600), 0)]))
        }
        #expect(a.leaks.count == 1)
        m.resetTrends()
        (a, _) = m.observe(MemorySample(t: 10800 + 38 * 600, bootTime: 0, swapUsedMB: 3000,
            pressureLevel: 1, procs: [proc("somesystemd", 600 + 150 * (38 * 600 / 3600), 0)]))
        #expect(a.leaks.isEmpty)
    }

    /// One bad sample stays quiet; two consecutive confirm an alert.
    @Test func debounce() {
        var m = MemoryMonitor()
        let leak = [proc("fseventsd", 3000, 2000)]
        #expect(m.observe(sample(0, leak)).1 == nil)
        #expect(m.observe(sample(600, leak)).1 == .alert(.restart(estimatedFreeMB: 3000)))
    }

    /// A re-alert within 6 h is suppressed unless leaks grew ≥50%.
    @Test func cooldownAndGrowth() {
        var m = MemoryMonitor()
        let small = [proc("fseventsd", 3000, 2000)]
        _ = m.observe(sample(0, small)); _ = m.observe(sample(600, small))
        // clear it → .cleared once healthy holds for 2 samples
        let healthy = [proc("fseventsd", 100, 50)]
        var evs: [MemoryEvent] = []
        for i in 2...3 {
            let (_, ev) = m.observe(sample(Double(i) * 600, healthy))
            if let ev { evs.append(ev) }
        }
        #expect(evs == [.cleared])
        // same-size leak again within 6 h → suppressed by cooldown
        evs = []
        for i in 4...5 {
            let (_, ev) = m.observe(sample(Double(i) * 600, small))
            if let ev { evs.append(ev) }
        }
        #expect(evs.isEmpty)
        // grown 2× → re-alert despite cooldown
        let big = [proc("fseventsd", 7000, 4000)]
        evs = []
        for i in 6...7 {
            let (_, ev) = m.observe(sample(Double(i) * 600, big))
            if let ev { evs.append(ev) }
        }
        #expect(evs.contains(.alert(.restart(estimatedFreeMB: 7000))))
    }

    /// While the alert is up the estimate tracks the live numbers, and
    /// ≥1.5× growth re-alerts once (then the new baseline applies).
    @Test func estimateRefreshesAndGrowthRealert() {
        var m = MemoryMonitor()
        _ = m.observe(sample(0, [proc("fseventsd", 3000, 2000)]))
        _ = m.observe(sample(600, [proc("fseventsd", 3000, 2000)]))
        // same kind, bigger numbers → current estimate updates, no event
        let (a, ev) = m.observe(sample(1200, [proc("fseventsd", 4000, 2500)]))
        #expect(ev == nil)
        #expect(a.recommendation == .restart(estimatedFreeMB: 4000))
        // +50% growth → one re-alert, not on every later sample
        let e1 = m.observe(sample(1800, [proc("fseventsd", 6000, 4000)])).1
        #expect(e1 == .alert(.restart(estimatedFreeMB: 6000)))
        #expect(m.observe(sample(2400, [proc("fseventsd", 6100, 4000)])).1 == nil)
    }

    /// Two same-name daemons count as one combined process.
    @Test func sameNameAggregation() {
        var m = MemoryMonitor()
        _ = m.observe(sample(0, [
            proc("mds_stores", 1300, 600), proc("mds_stores", 900, 400),
        ]))
        let (a, _) = m.observe(sample(600, [
            proc("mds_stores", 1300, 600), proc("mds_stores", 900, 400),
        ]))
        #expect(a.leaks == [Leak(name: "mds_stores", sizeMB: 2200, reason: .threshold)])
        // and user-side top consumers aggregate too
        let (a2, _) = m.observe(sample(1200, [
            proc("mds_stores", 1300, 600), proc("mds_stores", 900, 400),
            proc("Orca Helper", 100, 0, 502), proc("Orca Helper", 200, 0, 502),
        ]))
        #expect(a2.topConsumer == NamedMB(name: "mds_stores", mb: 2200))
    }
}

private extension MemoryEvent {
    var alertOrNil: Recommendation? {
        if case .alert(let r) = self { return r }
        return nil
    }
}

@Suite struct MemoryLearnerTests {
    private func proc(_ name: String, _ mem: Double, _ cmprs: Double,
                      _ uid: Int32 = 0) -> ProcSample {
        ProcSample(pid: 1, name: name, memMB: mem, cmprsMB: cmprs, uid: uid)
    }
    private func sample(_ t: Double, boot: Double, swap: Double = 3000,
                        _ procs: [ProcSample]) -> MemorySample {
        MemorySample(t: t, bootTime: boot, swapUsedMB: swap,
                     pressureLevel: 1, procs: procs)
    }

    /// Two boots of p95 ~500 MB → healthy baseline → threshold = 500×10
    /// capped at seed×4.
    @Test func baselineAfterTwoBoots() {
        var l = MemoryLearner()
        for i in 0..<20 {
            l.observe(sample(Double(i) * 600, boot: 0,
                             [proc("WiFiAgent", 15, 0)]), systemNames: ["WiFiAgent"])
        }
        // boot 2 triggers finalize of boot 1
        l.observe(sample(86400 + 600, boot: 86400,
                         [proc("WiFiAgent", 15, 0)]), systemNames: ["WiFiAgent"])
        #expect(l.baselines["WiFiAgent"]?.boots == 1)
        #expect(l.threshold("WiFiAgent") == 512)  // still seeded
        // boot 3 finalizes boot 2 → boots=2 → learned threshold
        for i in 0..<20 {
            l.observe(sample(86400 + Double(i + 1) * 600, boot: 86400,
                             [proc("WiFiAgent", 15, 0)]), systemNames: ["WiFiAgent"])
        }
        l.observe(sample(172800 + 600, boot: 172800, []), systemNames: [])
        #expect(l.baselines["WiFiAgent"]?.boots == 2)
        #expect(l.threshold("WiFiAgent") == 300)  // 15×10 clamped to floor
    }

    /// Alert said ~25 GB, restart freed only ~5 GB → false positive,
    /// fseventsd multiplier ×1.5.
    @Test func falsePositiveRaisesMultiplier() {
        var l = MemoryLearner()
        let pre = sample(0, boot: -3600, [proc("fseventsd", 25000, 22000)])
        let post = sample(3600, boot: 0, [proc("fseventsd", 20000, 19000)])
        let notes = l.recordRestart(pre: pre, post: post, alertActiveBefore: true,
                                    predictedMB: 25000, systemNames: ["fseventsd"], t: 3600)
        #expect(l.scorecard.falsePositives == 1)
        #expect(l.multipliers["fseventsd"] == 15)
        #expect(!notes.isEmpty)
    }

    /// Restart freed 20 GB of the predicted 25 → true positive; and a
    /// daemon that shrank ≥2 GB without an alert is a miss that lowers
    /// its threshold.
    @Test func truePositiveAndMissed() {
        var l = MemoryLearner()
        let pre = sample(0, boot: -3600, [
            proc("fseventsd", 25000, 22000), proc("somesysd", 4100, 100),
        ])
        let post = sample(3600, boot: 0, [
            proc("fseventsd", 140, 40), proc("somesysd", 350, 50),
        ])
        let notes = l.recordRestart(pre: pre, post: post, alertActiveBefore: true,
                                    predictedMB: 25000, systemNames: ["fseventsd"], t: 3600)
        #expect(l.scorecard.truePositives == 1)
        #expect(l.scorecard.accuracy == 1)
        #expect(notes.contains { $0.text.contains("đúng") })

        l = MemoryLearner()
        let pre2 = sample(0, boot: -3600, [proc("somesysd", 4100, 100)])
        let post2 = sample(3600, boot: 0, [proc("somesysd", 350, 50)])
        _ = l.recordRestart(pre: pre2, post: post2, alertActiveBefore: false,
                            predictedMB: nil, systemNames: [], t: 3600)
        #expect(l.scorecard.missed == 1)
        #expect(l.overrides["somesysd"] == 3280)  // 0.8 × 4100 pre-cost
        #expect(l.threshold("somesysd") == 3280)
    }

    /// A learned (baseline-based) threshold can't hide behind the seed
    /// cap: a miss overrides it below the learned value.
    @Test func missedLowersLearnedThreshold() {
        var l = MemoryLearner()
        // two boots of p95 = 300 → learned threshold 3000
        for boot in 0..<3 {
            for i in 0..<20 {
                l.observe(sample(boot == 0 ? Double(i) * 600
                                         : Double(boot) * 86400 + Double(i) * 600,
                                 boot: Double(boot) * 86400,
                                 [proc("daemonx", 300, 0)]), systemNames: ["daemonx"])
            }
        }
        #expect(l.baselines["daemonx"]?.boots == 2)
        #expect(l.threshold("daemonx") == 3000)
        // 2600 held, 2400 freed, no alert → override caps it at 2080
        let pre = sample(100, boot: -3600, [proc("daemonx", 2600, 0)])
        let post = sample(3600, boot: 3 * 86400, [proc("daemonx", 200, 0)])
        _ = l.recordRestart(pre: pre, post: post, alertActiveBefore: false,
                            predictedMB: nil, systemNames: ["daemonx"], t: 3600)
        #expect(l.scorecard.missed == 1)
        #expect(l.threshold("daemonx") <= 2080)
    }

    /// 3 snoozes in 3 days, no restart, no pressure → minRestartGain ×1.25;
    /// a later true positive decays it back toward 2048.
    @Test func nuisanceSnoozeAndDecay() {
        var l = MemoryLearner()
        l.recordSnooze(t: 0, underPressure: false)
        l.recordSnooze(t: 3600, underPressure: false)
        #expect(l.minRestartGainMB == 2048)
        l.recordSnooze(t: 7200, underPressure: false)
        #expect(l.minRestartGainMB == 2560)
        // snoozing while under real pressure doesn't count against us
        var l2 = MemoryLearner()
        for i in 0..<3 { l2.recordSnooze(t: Double(i) * 100, underPressure: true) }
        #expect(l2.minRestartGainMB == 2048)
        // TP decays ×0.9
        let pre = sample(0, boot: -3600, [proc("fseventsd", 25000, 22000)])
        let post = sample(3600, boot: 0, [proc("fseventsd", 140, 40)])
        _ = l.recordRestart(pre: pre, post: post, alertActiveBefore: true,
                            predictedMB: 25000, systemNames: ["fseventsd"], t: 3600)
        #expect(l.minRestartGainMB == 2304)
    }

    /// freed math: pre 23 GB swap → post 0.5 GB ≈ 22.5 GB freed.
    @Test func freedMath() {
        var l = MemoryLearner()
        let pre = sample(0, boot: -3600, swap: 23000, [proc("fseventsd", 25000, 22000)])
        let post = sample(3600, boot: 0, swap: 500, [proc("fseventsd", 140, 40)])
        _ = l.recordRestart(pre: pre, post: post, alertActiveBefore: true,
                            predictedMB: 25000, systemNames: ["fseventsd"], t: 3600)
        #expect(l.scorecard.restartsAfterAlert == 1)
        #expect(l.scorecard.avgFreedGB > 21 && l.scorecard.avgFreedGB < 23)
    }
}
