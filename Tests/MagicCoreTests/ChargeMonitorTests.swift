import Testing
@testable import MagicCore

@Suite struct ChargeMonitorTests {
    /// The measured 5 V fallback: 60 W/20 V adapter, contract at ~4.7 V.
    private func low(_ t: Double) -> ChargeSample {
        ChargeSample(t: t, onAC: true, adapterW: 60, adapterV: 20,
                     inV: 4.66, inW: 13.6, systemW: 25.6)
    }
    /// After replug: 19.7 V, ~55 W in, battery charging ~26 W.
    private func good(_ t: Double) -> ChargeSample {
        ChargeSample(t: t, onAC: true, adapterW: 60, adapterV: 20,
                     inV: 19.7, inW: 54.6, systemW: 28.8)
    }
    private func events(_ m: inout ChargeMonitor, _ samples: [ChargeSample]) -> [ChargeEvent] {
        samples.compactMap { m.observe($0) }
    }

    /// 5 V contract held past settling + 15 s confirms lowVoltage; a
    /// shorter hold stays quiet. (Candidate time starts after the 10 s
    /// settling window, so "held" below counts post-settling.)
    @Test func lowVoltageHolds() {
        var m = ChargeMonitor()
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 30, by: 5) { evs += events(&m, [low(t)]) }
        #expect(evs == [.alert(.lowVoltage)])
        #expect(m.problem == .lowVoltage)
    }

    @Test func lowVoltageShortHoldIsQuiet() {
        var m = ChargeMonitor()
        // bad only t=10..19 (10 s post-settle) then healthy
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 60, by: 5) {
            evs += events(&m, [t < 20 ? low(t) : good(t)])
        }
        #expect(evs.isEmpty)
        #expect(m.problem == nil)
    }

    /// A bad first 10 s is inside the settling window — no alert.
    @Test func settlingIgnoresBadFirst10s() {
        var m = ChargeMonitor()
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 50, by: 5) {
            evs += events(&m, [t < 10 ? low(t) : good(t)])
        }
        #expect(evs.isEmpty)
    }

    /// Confirmed problem + 10 s healthy → recovered; healthy alone never
    /// emits recovered.
    @Test func recoveryNeedsAlert() {
        var m = ChargeMonitor()
        #expect(events(&m, (0...60).map { good(Double($0) * 5) }.flatMap { [$0] }).isEmpty)

        m = ChargeMonitor()
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 30, by: 5) { evs += events(&m, [low(t)]) }
        for t in stride(from: 35.0, through: 90, by: 5) { evs += events(&m, [good(t)]) }
        #expect(evs == [.alert(.lowVoltage), .recovered])
        #expect(m.problem == nil)
    }

    /// A 20 s, 10 W deficit spike (transient load) then healthy → no alert.
    @Test func shortDeficitSpikeIsQuiet() {
        var m = ChargeMonitor()
        let spike = ChargeSample(t: 0, onAC: true, adapterW: 60, adapterV: 20,
                                 inV: 19.7, inW: 45, systemW: 55)
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 80, by: 5) {
            var s = t >= 35 && t < 55 ? spike : good(t)
            s.t = t
            evs += events(&m, [s])
        }
        #expect(evs.isEmpty)
    }

    /// Sustained deficit at 55/60 W in → loadExceedsAdapter (in ≥ 85% of
    /// advertised); same deficit at 14 W in with good voltage → underpowered.
    @Test func deficitClassification() {
        var m = ChargeMonitor()
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 60, by: 5) {
            evs += events(&m, [ChargeSample(t: t, onAC: true, adapterW: 60,
                adapterV: 20, inV: 19.7, inW: 55, systemW: 70)])
        }
        #expect(evs == [.alert(.loadExceedsAdapter)])

        m = ChargeMonitor()
        evs = []
        for t in stride(from: 0.0, through: 60, by: 5) {
            evs += events(&m, [ChargeSample(t: t, onAC: true, adapterW: 60,
                adapterV: 20, inV: 19.7, inW: 14, systemW: 26)])
        }
        #expect(evs == [.alert(.underpowered)])
    }

    /// Unplug mid-alert: nothing emitted, state cleared.
    @Test func unplugResets() {
        var m = ChargeMonitor()
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 30, by: 5) { evs += events(&m, [low(t)]) }
        #expect(evs == [.alert(.lowVoltage)])
        #expect(m.observe(ChargeSample(t: 40, onAC: false)) == nil)
        #expect(m.problem == nil)
        // replug is healthy — no lingering .recovered
        #expect(events(&m, (9...20).map { good(Double($0) * 5) }).isEmpty)
    }

    /// Second confirmed problem within 60 s suppresses its alert; once the
    /// cooldown lapses the pending alert is delivered.
    @Test func alertCooldown() {
        var m = ChargeMonitor()
        var evs: [ChargeEvent] = []
        for t in stride(from: 0.0, through: 30, by: 5) { evs += events(&m, [low(t)]) }
        #expect(evs == [.alert(.lowVoltage)])
        // kind change at t=35 (voltage fine, deficit high): streak needs 15 s,
        // but the window must flush old 12 W-deficit samples too — deficit is
        // even higher (14 W) so the candidate switches at t=35.
        for t in stride(from: 35.0, through: 60, by: 5) {
            evs += events(&m, [ChargeSample(t: t, onAC: true, adapterW: 60,
                adapterV: 20, inV: 19.7, inW: 56, systemW: 70)])
        }
        // confirmed at t=50 (15 s streak), alert suppressed (last alert t=25)
        #expect(evs == [.alert(.lowVoltage)])
        #expect(m.problem == .loadExceedsAdapter)
        for t in stride(from: 65.0, through: 90, by: 5) {
            evs += events(&m, [ChargeSample(t: t, onAC: true, adapterW: 60,
                adapterV: 20, inV: 19.7, inW: 56, systemW: 70)])
        }
        #expect(evs == [.alert(.lowVoltage), .alert(.loadExceedsAdapter)])
    }

    /// Missing SMC values never perturb the state machine.
    @Test func missingValuesNoop() {
        var m = ChargeMonitor()
        #expect(m.observe(ChargeSample(t: 0, onAC: true)) == nil)
        #expect(m.observe(ChargeSample(t: 5, onAC: true, adapterW: 60,
                                       adapterV: 20, inV: 4.66)) == nil)
        #expect(m.problem == nil)
        for t in stride(from: 0.0, through: 30, by: 5) {
            _ = m.observe(ChargeSample(t: t, onAC: true, adapterW: 60,
                                       adapterV: 20, inV: 4.66, inW: 13.6,
                                       systemW: t == 15 ? nil : 25.6))
        }
        #expect(m.problem == .lowVoltage)
    }
}
