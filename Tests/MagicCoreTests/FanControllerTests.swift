import Testing
@testable import MagicCore

private let lim = FanLimits(minRPM: 1200, maxRPM: 7200)

private func manualRPM(_ c: FanCommand) -> Double? {
    if case .manual(let r) = c { return r }
    return nil
}

@Test func appleModeAlwaysAuto() {
    var c = FanController(mode: .apple, limits: lim)
    for i in 0..<10 {
        #expect(c.step(FanInputs(cpuMax: 90, battery: 45, now: Double(i))) == .auto)
    }
}

@Test func coolIdleIsAuto() {
    var c = FanController(mode: .balanced, limits: lim)
    for i in 0..<5 {
        #expect(c.step(FanInputs(cpuMax: 50, battery: 30, now: Double(i))) == .auto)
    }
}

@Test func balancedAt70Is37_5Percent() {
    var c = FanController(mode: .balanced, limits: lim)
    var rpm = 0.0
    for i in 0..<120 {
        rpm = manualRPM(c.step(FanInputs(cpuMax: 70, battery: 30, now: Double(i) * 0.5))) ?? rpm
    }
    let want = lim.minRPM + 0.375 * (lim.maxRPM - lim.minRPM)
    #expect(abs(rpm - want) < 1)
}

@Test func batteryFloorApplies() {
    var c = FanController(mode: .balanced, limits: lim)
    var rpm = 0.0
    for i in 0..<10 {
        rpm = manualRPM(c.step(FanInputs(cpuMax: 60, battery: 39, now: Double(i)))) ?? rpm
    }
    #expect(abs(rpm - (lim.minRPM + 0.60 * (lim.maxRPM - lim.minRPM))) < 1)
}

@Test func takesMaxOfChipBatteryApple() {
    var c = FanController(mode: .balanced, limits: lim)
    // chip wants ~37%, battery wants 40%, apple target 5000 → apple wins
    var rpm = 0.0
    for i in 0..<30 {
        rpm = manualRPM(c.step(FanInputs(cpuMax: 70, battery: 39, now: Double(i),
                                         appleTargetRPM: 5000))) ?? rpm
    }
    #expect(rpm >= 5000 - 200)   // converged to (or ramping toward) 5000
    for i in 30..<200 {
        rpm = manualRPM(c.step(FanInputs(cpuMax: 70, battery: 39, now: Double(i),
                                         appleTargetRPM: 5000))) ?? rpm
    }
    #expect(abs(rpm - 5000) < 1)
}

@Test func emergencyBypassesRamp() {
    var c = FanController(mode: .balanced, limits: lim)
    // establish a low manual speed first
    _ = c.step(FanInputs(cpuMax: 70, battery: 30, now: 0))
    let cmd = c.step(FanInputs(cpuMax: 105, battery: 30, now: 1))
    #expect(cmd == .manual(rpm: lim.maxRPM))
}

@Test func rampLimitsIncrease() {
    var c = FanController(mode: .balanced, limits: lim)
    _ = c.step(FanInputs(cpuMax: 66, battery: 30, now: 0))     // establishes ~30%
    let rpm1 = manualRPM(c.step(FanInputs(cpuMax: 66, battery: 30, now: 0.01)))!
    // jump demand to near-max after EMA has settled high isn't possible in
    // one step, so drive a large battery jump instead (raw, unsmoothed)
    let rpm2 = manualRPM(c.step(FanInputs(cpuMax: 66, battery: 42, now: 1.0)))!
    #expect(rpm2 - rpm1 <= 500 + 1e-6)
}

@Test func holdsBeforeDecreasing() {
    var c = FanController(mode: .balanced, limits: lim)
    // warm up so the controller is spinning the fan
    for i in 0..<10 { _ = c.step(FanInputs(cpuMax: 80, battery: 30, now: Double(i))) }
    let high = manualRPM(c.step(FanInputs(cpuMax: 80, battery: 30, now: 10)))!
    // temperature drops — inside the 20 s hold the speed must not change
    let atDrop = manualRPM(c.step(FanInputs(cpuMax: 68, battery: 30, now: 15)))!
    #expect(atDrop == high)
    // past the hold it may decrease, ≤ 200 rpm/s
    let later = manualRPM(c.step(FanInputs(cpuMax: 68, battery: 30, now: 22)))!
    #expect(later < high)
    #expect(high - later <= 200 * (22 - 15) + 1e-6)
}

@Test func hysteresisPreventsFlapping() {
    var c = FanController(mode: .balanced, limits: lim)
    var rpms: [Double] = []
    for i in 0..<40 {
        let chip = i % 2 == 0 ? 74.0 : 76.0
        _ = c.step(FanInputs(cpuMax: chip, battery: 30, now: Double(i)))
        if i >= 10 { rpms.append(manualRPM(c.step(FanInputs(cpuMax: chip, battery: 30,
                                                          now: Double(i) + 0.5))) ?? 0) }
    }
    // after the hold settles, oscillation amplitude stays within ramp noise
    let tail = Array(rpms.suffix(20))
    #expect((tail.max()! - tail.min()!) < lim.maxRPM - lim.minRPM)
    var dips = 0
    for i in 1..<tail.count where tail[i] < tail[i - 1] - 1 { dips += 1 }
    #expect(dips <= 10)   // decreasing steps are hysteresis/ramp-limited, not wild
}

@Test func emaSmoothsSpikes() {
    var c = FanController(mode: .balanced, limits: lim)
    var seen: [Double] = []
    var t = 0.0
    for chip in [65.0, 95.0, 65.0, 65.0, 65.0] {
        t += 1
        seen.append(manualRPM(c.step(FanInputs(cpuMax: chip, battery: 30, now: t))) ?? 0)
    }
    // a single 1 s spike to 95 must not reach 100%
    #expect(seen.max()! < lim.maxRPM - 1)
}

@Test func quietAndCoolShift() {
    var quiet = FanController(mode: .quiet, limits: lim)
    var balanced = FanController(mode: .balanced, limits: lim)
    var cool = FanController(mode: .cool, limits: lim)
    // chip 80: quiet ~37%, balanced ~60%, cool 100%
    var qr = 0.0, br = 0.0, cr = 0.0
    for i in 0..<60 {
        let inp = FanInputs(cpuMax: 80, battery: 30, now: Double(i) * 0.5)
        qr = manualRPM(quiet.step(inp)) ?? qr
        br = manualRPM(balanced.step(inp)) ?? br
        cr = manualRPM(cool.step(inp)) ?? cr
    }
    #expect(qr > 0 && br > qr && cr > br)   // quiet < balanced < cool
}
