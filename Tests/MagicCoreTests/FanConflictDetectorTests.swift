import Testing
@testable import MagicCore

@Suite struct FanConflictDetectorTests {
    /// Up-ramp at the 500 rpm/s limit: each tick's readback equals the
    /// previous sent value — must never look foreign.
    @Test func rampingIsNotConflict() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        var t = 1000.0
        for s in [5755.0, 5867, 6101, 6481, 6879] {
            results.append(d.observe(readMode: 1, readTarget: s,
                                     prevSent: s, sentAgo: 1.0, now: t))
            t += 1
        }
        #expect(results == [false, false, false, false, false])
    }

    @Test func downRampIsNotConflict() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        var t = 1000.0
        for s in stride(from: 6998.0, through: 6199.0, by: -200) {
            results.append(d.observe(readMode: 1, readTarget: s,
                                     prevSent: s, sentAgo: 1.0, now: t))
            t += 1
        }
        #expect(results.allSatisfy { !$0 })
    }

    /// SMC readback says auto three ticks in a row while we command
    /// manual — someone (or the watchdog) is driving it back.
    @Test func modeAutoThreeTimesIsConflict() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        for i in 1...3 {
            results.append(d.observe(readMode: 0, readTarget: 7000,
                                     prevSent: 7000, sentAgo: 1, now: Double(i)))
        }
        #expect(results == [false, false, true])
    }

    @Test func foreignTargetIsConflict() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        for i in 1...3 {
            results.append(d.observe(readMode: 1, readTarget: 3000,
                                     prevSent: 7000, sentAgo: 1, now: Double(i)))
        }
        #expect(results == [false, false, true])
    }

    /// A send < 0.5 s ago may not be applied yet — don't count it.
    @Test func recentSendIsIgnored() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        for i in 0..<5 {
            results.append(d.observe(readMode: 0, readTarget: 3000,
                                     prevSent: 7000, sentAgo: 0.2, now: Double(i)))
        }
        #expect(results.allSatisfy { !$0 })
    }

    /// A non-foreign tick resets the streak.
    @Test func streakResetsOnMatchingReadback() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        let reads: [(UInt8, Double)] = [(1, 3000), (1, 3000), (1, 7000),
                                        (1, 3000), (1, 3000), (1, 3000)]
        for (i, r) in reads.enumerated() {
            results.append(d.observe(readMode: r.0, readTarget: r.1,
                                     prevSent: 7000, sentAgo: 1, now: Double(i)))
        }
        #expect(results == [false, false, false, false, false, true])
    }

    /// Last command was auto — nothing to compare, never counts.
    @Test func autoPreviousIsIgnored() {
        var d = FanConflictDetector()
        var results: [Bool] = []
        for i in 0..<5 {
            results.append(d.observe(readMode: 0, readTarget: nil,
                                     prevSent: nil, sentAgo: 1, now: Double(i)))
        }
        #expect(results.allSatisfy { !$0 })
    }
}
