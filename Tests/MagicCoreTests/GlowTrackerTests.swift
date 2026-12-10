import Testing
@testable import MagicCore

@Suite struct GlowTrackerTests {
    /// Feed `n` samples of temp `t` at 1 s spacing; returns the tracker.
    private func feed(_ g: inout GlowTracker, _ t: Double, n: Int, from t0: inout Double) {
        for _ in 0..<n { g.sample(t, at: t0); t0 += 1 }
    }

    @Test func attentionNeedsFiveSamples() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        feed(&g, 92, n: 4, from: &t)
        #expect(g.level == .none)
        feed(&g, 92, n: 1, from: &t)
        #expect(g.level == .attention)
    }

    @Test func alertAfterFiveHotSamples() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        feed(&g, 92, n: 5, from: &t)
        #expect(g.level == .attention)
        feed(&g, 101, n: 5, from: &t)
        #expect(g.level == .alert)
    }

    @Test func alertHoldsThenDropsToAttention() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        feed(&g, 92, n: 5, from: &t)
        feed(&g, 101, n: 5, from: &t)
        #expect(g.level == .alert)
        feed(&g, 98, n: 20, from: &t)          // 98 ≥ 100-3, stays alert
        #expect(g.level == .alert)
        feed(&g, 96, n: 9, from: &t)           // < alert-3 but only 9 samples
        #expect(g.level == .alert)
        feed(&g, 96, n: 1, from: &t)
        #expect(g.level == .attention)
    }

    @Test func attentionDropsToNone() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        feed(&g, 92, n: 5, from: &t)
        #expect(g.level == .attention)
        feed(&g, 86, n: 9, from: &t)
        #expect(g.level == .attention)
        feed(&g, 86, n: 1, from: &t)
        #expect(g.level == .none)
    }

    @Test func trendRisingFallingStable() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        for i in 0..<6 { g.sample(70 + Double(i), at: t); t += 1 }
        guard case .rising(let rate) = g.trend else {
            Issue.record("expected rising, got \(g.trend)"); return
        }
        #expect(abs(rate - 1) < 1e-9)

        var g2 = GlowTracker(attention: 90, alert: 100)
        var t2 = 0.0
        for i in 0..<6 { g2.sample(90 - Double(i), at: t2); t2 += 1 }
        #expect(g2.trend == .falling)

        var g3 = GlowTracker(attention: 90, alert: 100)
        var t3 = 0.0
        for _ in 0..<10 { g3.sample(80.0, at: t3); t3 += 1 }
        #expect(g3.trend == .stable)
    }

    @Test func trendBecomesRisingWithinSixSamples() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        for i in 0..<5 { g.sample(70 + Double(i), at: t); t += 1 }
        #expect(g.trend == .stable)          // classification held only 2 samples
        g.sample(75, at: t)
        #expect(g.trend != .stable)          // published on the 3rd rising sample
    }

    @Test func jitterStaysStable() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        for i in 0..<60 {
            let j = [1.0, -0.6, 0.8, -1.0, 0.4, -0.2][i % 6]   // ±1 °C noise, ~flat
            g.sample(95 + j, at: t); t += 1
            #expect(g.trend == .stable)
        }
    }

    @Test func singleSpikeDoesNotFlipTrend() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        feed(&g, 80, n: 12, from: &t)
        g.sample(85, at: t); t += 1          // one hot blip
        feed(&g, 80, n: 8, from: &t)
        #expect(g.trend == .stable)
    }

    @Test func spread() {
        var g = GlowTracker(attention: 90, alert: 100)
        var t = 0.0
        #expect(g.spread == 0)
        feed(&g, 92, n: 5, from: &t)
        // attention, spread = (92-90)/(99-90)
        #expect(abs(g.spread - 2.0 / 9.0) < 1e-9)
        feed(&g, 101, n: 5, from: &t)
        #expect(g.spread == 1)
    }

    @Test func risePeriodClamps() {
        #expect(GlowTracker.risePeriod(rate: 0.5) == 6)
        #expect(GlowTracker.risePeriod(rate: 1) == 6)
        #expect(GlowTracker.risePeriod(rate: 3) == 2)
        #expect(GlowTracker.risePeriod(rate: 10) == 2)
    }
}
