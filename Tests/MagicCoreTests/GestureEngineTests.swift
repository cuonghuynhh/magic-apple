import Testing
@testable import MagicCore

private let geo = DeviceGeometry(widthMM: 160, heightMM: 115)

// Builds touch frames at 8 ms intervals; finger positions are in millimetres
// and converted to normalized coordinates using `geo`.
private final class Script {
    private var t = 0.0
    private var touches: [Int32: (x: Double, y: Double)] = [:]
    private(set) var frames: [TouchFrame] = []

    private func emit(_ dt: Double = 0.008) {
        t += dt
        frames.append(TouchFrame(timestamp: t, touches: touches.map {
            Touch(id: $0.key, x: $0.value.x / geo.widthMM, y: $0.value.y / geo.heightMM)
        }))
    }

    func down(_ id: Int32, x: Double, y: Double, dt: Double = 0.008) {
        touches[id] = (x, y); emit(dt)
    }
    func up(_ id: Int32, dt: Double = 0.008) {
        touches[id] = nil; emit(dt)
    }
    func move(_ ids: [Int32], dx: Double, dy: Double, over dur: Double) {
        let steps = max(1, Int(dur / 0.008))
        for _ in 0..<steps {
            for id in ids {
                guard var p = touches[id] else { continue }
                p.x += dx / Double(steps); p.y += dy / Double(steps)
                touches[id] = p
            }
            emit()
        }
    }
    func move(_ id: Int32, dx: Double, dy: Double, over dur: Double) { move([id], dx: dx, dy: dy, over: dur) }
    func wait(_ dur: Double) {
        for _ in 0..<max(1, Int(dur / 0.008)) { emit() }
    }
}

private func makeEngine(enabled: Set<Trigger>? = nil) -> GestureEngine {
    GestureEngine(geometry: geo, thresholds: .default,
                  enabled: enabled ?? Set(AppConfig.default.bindings.map(\.trigger)))
}

private func run(_ e: GestureEngine, _ s: Script) -> [GestureEvent] {
    s.frames.flatMap { e.process($0) }
}

private func tapScript(duration waitTime: Double = 0.04) -> Script {
    let s = Script()
    s.down(1, x: 60, y: 50); s.down(2, x: 80, y: 50); s.down(3, x: 100, y: 50)
    s.wait(waitTime)
    s.up(1); s.up(2); s.up(3)
    return s
}

@Test func threeFingerTapFires() {
    #expect(run(makeEngine(), tapScript()) == [.discrete(.tap(fingers: 3))])
}

@Test func threeFingerSlowTapIsNearMiss() {
    #expect(run(makeEngine(), tapScript(duration: 0.21)) == [.nearMiss(.tap(fingers: 3), .tapMaxDuration)])
}

@Test func tipTapLeftAndRight() {
    let s = Script()
    s.down(1, x: 80, y: 50)
    s.wait(0.15)
    s.down(2, x: 60, y: 50)
    s.wait(0.05)
    s.up(2)
    s.wait(0.05)
    s.down(3, x: 100, y: 50)
    s.wait(0.05)
    s.up(3)
    s.up(1)
    #expect(run(makeEngine(), s) == [.discrete(.tipTap(side: .left)), .discrete(.tipTap(side: .right))])
}

@Test func twoFingerSimultaneousTapIsNotTipTap() {
    let s = Script()
    s.down(1, x: 80, y: 50); s.down(2, x: 60, y: 50)
    s.wait(0.05)
    s.up(1); s.up(2)
    #expect(run(makeEngine(), s).isEmpty)
}

@Test func threeFingerSwipeDownFiresOnce() {
    let s = Script()
    s.down(1, x: 60, y: 80); s.down(2, x: 80, y: 80); s.down(3, x: 100, y: 80)
    s.move([1, 2, 3], dx: 0, dy: -30, over: 0.3)
    s.up(1); s.up(2); s.up(3)
    let events = run(makeEngine(), s)
    #expect(events == [.discrete(.swipe(fingers: 3, direction: .down))])
}

@Test func threeFingerSwipeUpIgnored() {
    let s = Script()
    s.down(1, x: 60, y: 30); s.down(2, x: 80, y: 30); s.down(3, x: 100, y: 30)
    s.move([1, 2, 3], dx: 0, dy: 30, over: 0.3)
    s.up(1); s.up(2); s.up(3)
    #expect(run(makeEngine(), s).isEmpty)
}

@Test func threeFingerHorizontalDragStreams() {
    let s = Script()
    s.down(1, x: 50, y: 50); s.down(2, x: 70, y: 50); s.down(3, x: 90, y: 50)
    s.move([1, 2, 3], dx: 40, dy: 0, over: 0.4)
    s.up(1); s.up(2); s.up(3)
    let events = run(makeEngine(), s)
    #expect(events.first == .continuousBegan(.horizontalDrag(fingers: 3)))
    #expect(events.last == .continuousEnded(.horizontalDrag(fingers: 3)))
    let deltas = events.compactMap { e -> Double? in
        guard case .continuousChanged(_, let sample) = e else { return nil }
        return sample.deltaMM.x
    }
    #expect(!deltas.isEmpty)
    #expect(abs(deltas.reduce(0, +) - 36) <= 1)
}

@Test func edgeVerticalClaims() {
    let s = Script()
    s.down(1, x: 5, y: 40)
    s.move(1, dx: 0, dy: 30, over: 0.3)
    s.up(1)
    let events = run(makeEngine(), s)
    #expect(events.first == .holdPointer)
    #expect(events.count >= 3)
    #expect(events[1] == .continuousBegan(.edgeSlide(edge: .left, fingers: 1)))
    let dySum = events.compactMap { e -> Double? in
        guard case .continuousChanged(_, let sample) = e else { return nil }
        return sample.deltaMM.y
    }.reduce(0, +)
    #expect(abs(dySum - 30) <= Thresholds.default[.directionLockMM])
    #expect(events.suffix(2) == [.continuousEnded(.edgeSlide(edge: .left, fingers: 1)), .releasePointer(replay: false)])
}

@Test func edgeHorizontalReleasesWithReplay() {
    let s = Script()
    s.down(1, x: 5, y: 50)
    s.move(1, dx: 20, dy: 0, over: 0.2)
    s.up(1)
    let events = run(makeEngine(), s)
    #expect(events == [.holdPointer, .releasePointer(replay: true)])
}

@Test func edgeRestTimeoutReleases() {
    let s = Script()
    s.down(1, x: 5, y: 50)
    s.wait(0.4)
    s.up(1)
    let events = run(makeEngine(), s)
    #expect(events == [.holdPointer, .releasePointer(replay: true)])
}

@Test func outsideEdgeNoHold() {
    let s = Script()
    s.down(1, x: 40, y: 50)
    s.move(1, dx: 10, dy: 0, over: 0.1)
    s.up(1)
    #expect(run(makeEngine(), s).isEmpty)
}

@Test func fourFingerClickConsumed() {
    let e = makeEngine()
    let s = Script()
    s.down(1, x: 50, y: 50); s.down(2, x: 70, y: 50); s.down(3, x: 90, y: 50); s.down(4, x: 110, y: 50)
    s.wait(0.05)
    s.up(1); s.up(2); s.up(3); s.up(4)
    var events: [GestureEvent] = []
    for f in s.frames {
        events += e.process(f)
        if e.touchCount == 4 {
            #expect(e.consumeClick() == .click(fingers: 4))
        }
    }
    #expect(events.isEmpty)

    let e2 = makeEngine()
    let s2 = Script()
    s2.down(1, x: 50, y: 50); s2.down(2, x: 70, y: 50); s2.down(3, x: 90, y: 50)
    for f in s2.frames { _ = e2.process(f) }
    #expect(e2.consumeClick() == nil)
}

@Test func twoFingerScrollFiresNothing() {
    let s = Script()
    s.down(1, x: 70, y: 80); s.down(2, x: 90, y: 80)
    s.move([1, 2], dx: 0, dy: -30, over: 0.3)
    s.up(1); s.up(2)
    #expect(run(makeEngine(), s).isEmpty)
}

@Test func fourFingerSwipeFiresNothing() {
    let s = Script()
    s.down(1, x: 120, y: 50); s.down(2, x: 100, y: 50); s.down(3, x: 80, y: 50); s.down(4, x: 60, y: 50)
    s.move([1, 2, 3, 4], dx: -40, dy: 0, over: 0.4)
    s.up(1); s.up(2); s.up(3); s.up(4)
    #expect(run(makeEngine(), s).isEmpty)
}

@Test func disabledTriggerNeverEmitted() {
    var enabled = Set(AppConfig.default.bindings.map(\.trigger))
    enabled.remove(.tap(fingers: 3))
    #expect(run(makeEngine(enabled: enabled), tapScript()).isEmpty)
}

@Test func resetEndsContinuous() {
    let e = makeEngine()
    let s = Script()
    s.down(1, x: 50, y: 50); s.down(2, x: 70, y: 50); s.down(3, x: 90, y: 50)
    s.move([1, 2, 3], dx: 20, dy: 0, over: 0.2)
    for f in s.frames { _ = e.process(f) }
    #expect(e.reset() == [.continuousEnded(.horizontalDrag(fingers: 3))])

    let e2 = makeEngine()
    let s2 = Script()
    s2.down(1, x: 5, y: 50)
    for f in s2.frames { _ = e2.process(f) }
    #expect(e2.reset() == [.releasePointer(replay: true)])
}

@Test func tipTapAfterMovingRestFinger() {
    let s = Script()
    s.down(1, x: 60, y: 50)
    s.move(1, dx: 20, dy: 0, over: 0.2)   // rest finger moves 20 mm, then stops
    s.wait(0.2)
    s.down(2, x: 100, y: 50)              // tap right of it
    s.wait(0.05)
    s.up(2)
    s.up(1)
    #expect(run(makeEngine(), s) == [.discrete(.tipTap(side: .right))])
}

@Test func tipTapRestFingerMovingDuringTapRejected() {
    let s = Script()
    s.down(1, x: 80, y: 50)
    s.wait(0.2)
    s.down(2, x: 100, y: 50)
    s.move(1, dx: 3, dy: 0, over: 0.03)   // rest finger moves during B's tap
    s.up(2)
    s.up(1)
    #expect(run(makeEngine(), s).isEmpty)
}

@Test func secondaryClickSuppressedAroundTipTap() {
    let e = makeEngine()
    let s = Script()
    s.down(1, x: 80, y: 50)
    s.wait(0.15)
    s.down(2, x: 100, y: 50)
    s.wait(0.05)
    s.up(2)
    s.up(1)
    var suppressDuring = false
    var tAfterFire = 0.0
    for f in s.frames {
        for ev in e.process(f) {
            if ev == .discrete(.tipTap(side: .right)) { tAfterFire = f.timestamp }
        }
        if e.touchCount == 2 { suppressDuring = e.suppressesSecondaryClick(at: f.timestamp) }
    }
    #expect(suppressDuring)
    #expect(e.suppressesSecondaryClick(at: tAfterFire + 0.2))
    #expect(!e.suppressesSecondaryClick(at: tAfterFire + 0.3))

    let e2 = makeEngine()
    let s2 = Script()
    s2.down(1, x: 80, y: 50); s2.down(2, x: 60, y: 50)
    var flag = false
    for f in s2.frames {
        _ = e2.process(f)
        flag = e2.suppressesSecondaryClick(at: f.timestamp)
    }
    #expect(!flag)
}

@Test func tickFiresEdgeRestTimeout() {
    let e = makeEngine()
    let s = Script()
    s.down(1, x: 5, y: 50)
    var events: [GestureEvent] = []
    var last = 0.0
    for f in s.frames { events += e.process(f); last = f.timestamp }
    #expect(events == [.holdPointer])
    events += e.tick(at: last + 0.31)
    #expect(events == [.holdPointer, .releasePointer(replay: true)])
}

@Test func tickDrivesTabAutoRepeat() {
    let e = makeEngine()
    var scrub = TabScrubSession(geometry: geo, stepMM: 10)
    let s = Script()
    s.down(1, x: 125, y: 50); s.down(2, x: 135, y: 50); s.down(3, x: 145, y: 50)
    s.move([1, 2, 3], dx: 20, dy: 0, over: 0.1)  // reach the right edge (maxX >= 0.95), 2 steps
    var t = 0.0
    var steps = 0
    for f in s.frames {
        t = f.timestamp
        for ev in e.process(f) {
            if case .continuousChanged(_, let sm) = ev { steps += scrub.feed(sm) }
        }
    }
    // stationary at the edge; ticks drive repeats
    for i in 1...120 {
        for ev in e.tick(at: t + 0.008 * Double(i)) {
            if case .continuousChanged(_, let sm) = ev { steps += scrub.feed(sm) }
        }
    }
    #expect(steps >= 3)
}

@Test func noTicksNeededWhenIdle() {
    let e = makeEngine()
    #expect(!e.needsTicks)
    let s = Script()
    s.down(1, x: 80, y: 50); s.up(1)
    for f in s.frames { _ = e.process(f) }
    #expect(!e.needsTicks)
}

// MARK: - 4-finger click settled gate

private func fourTouches(engine e: GestureEngine, downAt t0: Double, now: Double) {
    _ = e.process(TouchFrame(timestamp: t0, touches: [
        Touch(id: 1, x: 0.3, y: 0.5), Touch(id: 2, x: 0.4, y: 0.5),
        Touch(id: 3, x: 0.5, y: 0.5), Touch(id: 4, x: 0.6, y: 0.5)]))
    if now > t0 {
        _ = e.process(TouchFrame(timestamp: now, touches: [
            Touch(id: 1, x: 0.3, y: 0.5), Touch(id: 2, x: 0.4, y: 0.5),
            Touch(id: 3, x: 0.5, y: 0.5), Touch(id: 4, x: 0.6, y: 0.5)]))
    }
}

@Test func settledFourFingerClickFires() {
    let e = GestureEngine(geometry: geo, thresholds: .default,
                          enabled: [.click(fingers: 4)])
    fourTouches(engine: e, downAt: 0, now: 0.2)
    #expect(e.fourFingerClickInfo(at: 0.2).settled == true)
}

@Test func recentTouchChangeBlocks() {
    let e = GestureEngine(geometry: geo, thresholds: .default,
                          enabled: [.click(fingers: 4)])
    _ = e.process(TouchFrame(timestamp: 0, touches: [
        Touch(id: 1, x: 0.3, y: 0.5), Touch(id: 2, x: 0.4, y: 0.5), Touch(id: 3, x: 0.5, y: 0.5)]))
    // 4th finger lands 50 ms before the click
    _ = e.process(TouchFrame(timestamp: 0.15, touches: [
        Touch(id: 1, x: 0.3, y: 0.5), Touch(id: 2, x: 0.4, y: 0.5),
        Touch(id: 3, x: 0.5, y: 0.5), Touch(id: 4, x: 0.6, y: 0.5)]))
    #expect(e.fourFingerClickInfo(at: 0.2).settled == false)
}

@Test func youngTouchesBlock() {
    let e = GestureEngine(geometry: geo, thresholds: .default,
                          enabled: [.click(fingers: 4)])
    fourTouches(engine: e, downAt: 0, now: 0.1)
    #expect(e.fourFingerClickInfo(at: 0.1).settled == false)
}

// MARK: - click4 force ratio / clock domain

@Test func ratioAboveThresholdFires() {
    let e = GestureEngine(geometry: geo, thresholds: .default, enabled: [.click(fingers: 4)])
    let touches = (0..<4).map { Touch(id: Int32($0 + 1), x: 0.3 + Double($0) * 0.1, y: 0.5, size: 0.6) }
    _ = e.process(TouchFrame(timestamp: 0, touches: touches))
    _ = e.process(TouchFrame(timestamp: 0.2, touches: touches))
    _ = e.process(TouchFrame(timestamp: 0.3, touches: touches.map {
        Touch(id: $0.id, x: $0.x, y: $0.y, size: $0.size * 1.2) }))
    let i = e.fourFingerClickInfo(at: 0.3)
    #expect(i.settled)
    #expect(i.ratio > 1.1)
    #expect(i.shouldFire(forceRatio: 1.12))
}

@Test func ratioBelowBlocks() {
    let e = GestureEngine(geometry: geo, thresholds: .default, enabled: [.click(fingers: 4)])
    let touches = (0..<4).map { Touch(id: Int32($0 + 1), x: 0.3 + Double($0) * 0.1, y: 0.5, size: 0.6) }
    _ = e.process(TouchFrame(timestamp: 0, touches: touches))
    _ = e.process(TouchFrame(timestamp: 0.3, touches: touches))
    let i = e.fourFingerClickInfo(at: 0.3)
    #expect(i.settled)
    #expect(abs(i.ratio - 1) < 0.01)
    #expect(i.shouldFire(forceRatio: 1.12) == false)
}

@Test func ratioOneDisables() {
    let e = GestureEngine(geometry: geo, thresholds: .default, enabled: [.click(fingers: 4)])
    let touches = (0..<4).map { Touch(id: Int32($0 + 1), x: 0.3 + Double($0) * 0.1, y: 0.5, size: 0.6) }
    _ = e.process(TouchFrame(timestamp: 0, touches: touches))
    _ = e.process(TouchFrame(timestamp: 0.3, touches: touches))
    #expect(e.fourFingerClickInfo(at: 0.3).shouldFire(forceRatio: 1.0) == true)
}

@Test func baselineIgnoresFirst150ms() {
    let e = GestureEngine(geometry: geo, thresholds: .default, enabled: [.click(fingers: 4)])
    let touches = (0..<4).map { Touch(id: Int32($0 + 1), x: 0.3 + Double($0) * 0.1, y: 0.5, size: 0.9) }
    _ = e.process(TouchFrame(timestamp: 0, touches: touches))
    // lighter contact at 200ms — this is what sets the baseline
    _ = e.process(TouchFrame(timestamp: 0.2, touches: touches.map {
        Touch(id: $0.id, x: $0.x, y: $0.y, size: 0.5) }))
    _ = e.process(TouchFrame(timestamp: 0.3, touches: touches.map {
        Touch(id: $0.id, x: $0.x, y: $0.y, size: 0.62) }))
    let i = e.fourFingerClickInfo(at: 0.3)
    #expect(abs(i.baseline - 0.5 * 4) < 1e-9)
}

@Test func clickTimeUsesMtDomain() {
    // regression: CACurrentMediaTime vs MT clock made every click "settled"
    let e = GestureEngine(geometry: geo, thresholds: .default, enabled: [.click(fingers: 4)])
    let touches = (0..<4).map { Touch(id: Int32($0 + 1), x: 0.3 + Double($0) * 0.1, y: 0.5) }
    _ = e.process(TouchFrame(timestamp: 1_000_000, touches: touches))
    _ = e.process(TouchFrame(timestamp: 1_000_000.05, touches: touches))
    let i = e.fourFingerClickInfo(at: 1_000_000.05)
    #expect(i.settled == false)          // only 50 ms old
    #expect(i.ageMin < 200)              // ms, not seconds
}
