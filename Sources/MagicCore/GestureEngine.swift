import Foundation

public struct ContinuousSample: Equatable {
    public var deltaMM: SIMD2<Double>
    public var minX: Double
    public var maxX: Double
    public var timestamp: Double
    public init(deltaMM: SIMD2<Double>, minX: Double, maxX: Double, timestamp: Double) {
        self.deltaMM = deltaMM
        self.minX = minX
        self.maxX = maxX
        self.timestamp = timestamp
    }
}

public enum GestureEvent: Equatable {
    case discrete(Trigger)
    case continuousBegan(Trigger)
    case continuousChanged(Trigger, ContinuousSample)
    case continuousEnded(Trigger)
    case holdPointer
    case releasePointer(replay: Bool)
    case nearMiss(Trigger, ThresholdKey)
}

public final class GestureEngine {
    public init(geometry: DeviceGeometry, thresholds: Thresholds, enabled: Set<Trigger>) {
        self.geometry = geometry
        self.thresholds = thresholds
        self.enabled = enabled
    }

    public var thresholds: Thresholds
    public var enabled: Set<Trigger>
    public private(set) var touchCount = 0

    public let geometry: DeviceGeometry

    private struct TouchState {
        var downT: Double
        var downX: Double, downY: Double   // mm
        var x: Double, y: Double           // mm
        var prevX: Double, prevY: Double   // mm
        var maxDisp: Double                // mm
        var size: Double
        var density: Double
    }

    /// Decision data for a swallowed 4-finger click.
    public struct Click4Info: Equatable {
        public enum Reason: String, Equatable {
            case ok, recentLift, lightPress
        }
        /// ms the 4 fingers have been down (4th touch → click)
        public var rest: Double
        /// ms since the last touch-up on this device (large if none)
        public var lastLift: Double
        public var sizeSum: Double
        public var densitySum: Double
        /// Minimum sizeSum sampled while 4 fingers were down, starting
        /// 40 ms after the 4th touch landed.
        public var baseline: Double
        /// sizeSum / baseline — >1 means the press got firmer than resting.
        public var ratio: Double

        /// Blocks tap-to-click (recent lift) and light presses on a resting
        /// hand (rest ≥ 250 ms requires ratio ≥ forceRatio; forceRatio ≤ 1.0
        /// disables the force check).
        public func evaluate(forceRatio: Double) -> (fired: Bool, reason: Reason) {
            if lastLift < 150 { return (false, .recentLift) }
            if rest >= 250 && forceRatio > 1.0 && ratio < forceRatio {
                return (false, .lightPress)
            }
            return (true, .ok)
        }
    }

    private enum Axis { case vertical, horizontal }
    private enum EdgeMode { case none, pending, claimed, released }

    private struct TipCandidate {
        var restID: Int32
        var tapID: Int32
        var downT: Double
        var restX: Double, restY: Double   // rest-finger position (mm) at tap-down
        var side: Side
    }

    private var states: [Int32: TouchState] = [:]
    private var maxCount = 0
    private var downTimes: [Double] = []
    private var firstDownT = 0.0
    private var sessionWorstDisp = 0.0
    private var thirdDownT: Double?
    private var centroidAt3: SIMD2<Double>?       // mm
    private var lockAxis: Axis?
    private var lockCentroid = SIMD2<Double>()    // mm
    private var swipeEmitted = false
    private var maxNegDy = 0.0
    private var activeContinuous: Trigger?
    private var prevCentroid = SIMD2<Double>()    // mm
    private var edgeMode: EdgeMode = .none
    private var edgeTouchID: Int32 = -1
    private var edgeStartT = 0.0
    private var pendingTip: TipCandidate?
    private var clicked = false
    private var lastFrame: TouchFrame?
    private var lastTipTapFireT: Double?
    private var lastLiftAt: Double?
    private var fourDownAt: Double?
    private var clickBaseline = Double.infinity

    private var w: Double { geometry.widthMM }
    private var h: Double { geometry.heightMM }

    public var needsTicks: Bool { edgeMode == .pending || activeContinuous != nil }

    public func tick(at t: Double) -> [GestureEvent] {
        guard var f = lastFrame else { return [] }
        f.timestamp = t
        return process(f)
    }

    public func suppressesSecondaryClick(at t: Double) -> Bool {
        pendingTip != nil || (lastTipTapFireT.map { t - $0 <= 0.25 } ?? false)
    }

    public func consumeClick() -> Trigger? {
        let t = Trigger.click(fingers: touchCount)
        guard touchCount == 4, enabled.contains(t) else { return nil }
        clicked = true
        return t
    }

    /// Telemetry for a 4-finger click: rest duration, time since last lift,
    /// and the contact-area ratio vs the resting baseline.
    public func fourFingerClickInfo(at t: Double) -> Click4Info {
        let sizeSum = states.values.reduce(0) { $0 + $1.size }
        return Click4Info(
            rest: fourDownAt.map { (t - $0) * 1000 } ?? 0,
            lastLift: lastLiftAt.map { (t - $0) * 1000 } ?? 1e9,
            sizeSum: sizeSum,
            densitySum: states.values.reduce(0) { $0 + $1.density },
            baseline: clickBaseline.isFinite ? clickBaseline : sizeSum,
            ratio: clickBaseline.isFinite && clickBaseline > 0 ? sizeSum / clickBaseline : 1)
    }

    public func reset() -> [GestureEvent] {
        var events: [GestureEvent] = []
        if edgeMode == .pending {
            events.append(.releasePointer(replay: true))
        }
        if let c = activeContinuous {
            events.append(.continuousEnded(c))
        }
        if edgeMode == .claimed {
            events.append(.releasePointer(replay: false))
        }
        clearSession()
        return events
    }

    public func process(_ frame: TouchFrame) -> [GestureEvent] {
        lastFrame = frame
        var events: [GestureEvent] = []
        let now = frame.timestamp
        let wasEmpty = states.isEmpty

        // update tracked touches / detect downs
        var newDownIDs = Set<Int32>()
        for t in frame.touches {
            let tx = t.x * w, ty = t.y * h
            if var s = states[t.id] {
                s.prevX = s.x; s.prevY = s.y
                s.x = tx; s.y = ty
                s.maxDisp = max(s.maxDisp, hypot(tx - s.downX, ty - s.downY))
                sessionWorstDisp = max(sessionWorstDisp, s.maxDisp)
                s.size = t.size; s.density = t.density
                states[t.id] = s
            } else {
                states[t.id] = TouchState(downT: now, downX: tx, downY: ty,
                                          x: tx, y: ty, prevX: tx, prevY: ty, maxDisp: 0,
                                          size: t.size, density: t.density)
                newDownIDs.insert(t.id)
                downTimes.append(now)
                if downTimes.count == 1 { firstDownT = now }
            }
        }
        let upIDs = Set(states.keys).subtracting(frame.touches.map(\.id))
        if !upIDs.isEmpty { lastLiftAt = now }
        touchCount = frame.touches.count
        if touchCount == 4 {
            if fourDownAt == nil { fourDownAt = now; clickBaseline = .infinity }
            if now - fourDownAt! >= 0.040 {
                clickBaseline = min(clickBaseline, states.values.reduce(0) { $0 + $1.size })
            }
        } else {
            fourDownAt = nil
            clickBaseline = .infinity
        }

        maxCount = max(maxCount, touchCount)

        if wasEmpty && touchCount == 1, let t = frame.touches.first,
           enabled.contains(.edgeSlide(edge: .left, fingers: 1)),
           t.x * w <= thresholds[.edgeZoneMM] {
            edgeMode = .pending
            edgeTouchID = t.id
            edgeStartT = now
            events.append(.holdPointer)
        }

        let centroid = currentCentroid(frame)
        if touchCount == 3 && thirdDownT == nil && !clicked {
            thirdDownT = now
            centroidAt3 = centroid
        }

        // new touches after the first
        for t in frame.touches where newDownIDs.contains(t.id) && t.id != edgeTouchID {
            if edgeMode == .pending {
                resolveEdge(&events, claimed: false)
            }
            if frame.touches.count == 2, !clicked {
                if let rest = states.first(where: { $0.key != t.id }), now - rest.value.downT >= 0.10 {
                    pendingTip = TipCandidate(restID: rest.key, tapID: t.id, downT: now,
                                              restX: rest.value.x, restY: rest.value.y,
                                              side: t.x * w < rest.value.x ? .left : .right)
                }
            } else if frame.touches.count > 2 {
                pendingTip = nil
            }
        }

        // pending edge: movement lock / rest timeout
        if edgeMode == .pending, let s = states[edgeTouchID] {
            let dx = s.x - s.downX, dy = s.y - s.downY
            if hypot(dx, dy) >= thresholds[.directionLockMM] {
                resolveEdge(&events, claimed: abs(dy) > abs(dx))
            } else if now - edgeStartT >= 0.30 {
                resolveEdge(&events, claimed: false)
            }
        }

        // continuous deltas for the claimed edge slide
        if edgeMode == .claimed, let s = states[edgeTouchID] {
            emitChanged(&events, trigger: .edgeSlide(edge: .left, fingers: 1),
                        delta: SIMD2(s.x - s.prevX, s.y - s.prevY), frame: frame)
        }

        // 3-finger direction lock → vertical swipe / horizontal drag
        if touchCount == 3 && maxCount == 3 && !clicked && thirdDownT != nil && lockAxis == nil {
            let d = centroid - centroidAt3!
            if hypot(d.x, d.y) >= thresholds[.directionLockMM] {
                lockAxis = abs(d.y) > abs(d.x) ? .vertical : .horizontal
                lockCentroid = centroid
                if lockAxis == .horizontal, enabled.contains(.horizontalDrag(fingers: 3)) {
                    activeContinuous = .horizontalDrag(fingers: 3)
                    prevCentroid = centroid
                    events.append(.continuousBegan(.horizontalDrag(fingers: 3)))
                }
            }
        } else if activeContinuous == .horizontalDrag(fingers: 3) {
            if touchCount >= 3 {
                emitChanged(&events, trigger: .horizontalDrag(fingers: 3),
                            delta: centroid - prevCentroid, frame: frame)
                prevCentroid = centroid
            } else {
                events.append(.continuousEnded(.horizontalDrag(fingers: 3)))
                activeContinuous = nil
            }
        }
        if lockAxis == .vertical && touchCount == 3 {
            let dy = centroid.y - lockCentroid.y
            maxNegDy = min(maxNegDy, dy)
            if !swipeEmitted && dy <= -thresholds[.swipeMinMM] {
                swipeEmitted = true
                if enabled.contains(.swipe(fingers: 3, direction: .down)) {
                    events.append(.discrete(.swipe(fingers: 3, direction: .down)))
                }
            }
        }

        // ups
        for id in upIDs {
            guard states[id] != nil else { continue }
            if edgeMode == .pending && id == edgeTouchID {
                resolveEdge(&events, claimed: false)
            } else if edgeMode == .claimed && id == edgeTouchID {
                events.append(.continuousEnded(.edgeSlide(edge: .left, fingers: 1)))
                activeContinuous = nil
                events.append(.releasePointer(replay: false))
                edgeMode = .released
            }
            if let tip = pendingTip {
                if id == tip.tapID {
                    evaluateTipTap(&events, tip: tip, upT: now)
                    pendingTip = nil
                } else if id == tip.restID {
                    pendingTip = nil
                }
            }
            states[id] = nil
        }
        touchCount = states.count

        // session end
        if frame.touches.isEmpty && !upIDs.isEmpty {
            evaluateTap(&events, lastUpT: now)
            if lockAxis == .vertical && !swipeEmitted,
               enabled.contains(.swipe(fingers: 3, direction: .down)),
               -maxNegDy >= 0.6 * thresholds[.swipeMinMM], -maxNegDy < thresholds[.swipeMinMM] {
                events.append(.nearMiss(.swipe(fingers: 3, direction: .down), .swipeMinMM))
            }
            clearSession()
        }
        return events
    }

    // MARK: - internals

    private func resolveEdge(_ events: inout [GestureEvent], claimed: Bool) {
        guard edgeMode == .pending else { return }
        if claimed, enabled.contains(.edgeSlide(edge: .left, fingers: 1)) {
            edgeMode = .claimed
            activeContinuous = .edgeSlide(edge: .left, fingers: 1)
            events.append(.continuousBegan(.edgeSlide(edge: .left, fingers: 1)))
        } else {
            edgeMode = .released
            events.append(.releasePointer(replay: true))
        }
    }

    private func emitChanged(_ events: inout [GestureEvent], trigger: Trigger, delta: SIMD2<Double>, frame: TouchFrame) {
        let xs = frame.touches.map(\.x)
        events.append(.continuousChanged(trigger, ContinuousSample(
            deltaMM: delta, minX: xs.min() ?? 0, maxX: xs.max() ?? 0, timestamp: frame.timestamp)))
    }

    private func evaluateTipTap(_ events: inout [GestureEvent], tip: TipCandidate, upT: Double) {
        guard !clicked, let tap = states[tip.tapID], let rest = states[tip.restID] else { return }
        let trig = Trigger.tipTap(side: tip.side)
        guard enabled.contains(trig) else { return }
        guard hypot(rest.x - tip.restX, rest.y - tip.restY) <= thresholds[.tipTapRestMaxMoveMM] else { return }
        let dur = upT - tip.downT
        let maxDur = thresholds[.tapMaxDuration]
        let maxMove = thresholds[.tapMaxMovementMM]
        if dur <= maxDur && tap.maxDisp <= maxMove {
            lastTipTapFireT = upT
            events.append(.discrete(trig))
        } else if dur > maxDur && dur <= 1.5 * maxDur && tap.maxDisp <= maxMove {
            events.append(.nearMiss(trig, .tapMaxDuration))
        } else if tap.maxDisp > maxMove && tap.maxDisp <= 1.5 * maxMove && dur <= maxDur {
            events.append(.nearMiss(trig, .tapMaxMovementMM))
        }
    }

    private func evaluateTap(_ events: inout [GestureEvent], lastUpT: Double) {
        guard !clicked, maxCount == 3, lockAxis == nil else { return }
        guard enabled.contains(.tap(fingers: 3)) else { return }
        guard downTimes.count >= 3, downTimes[2] - downTimes[0] <= 0.08 else { return }
        let dur = lastUpT - firstDownT
        let maxDur = thresholds[.tapMaxDuration]
        let maxMove = thresholds[.tapMaxMovementMM]
        if dur <= maxDur && sessionWorstDisp <= maxMove {
            events.append(.discrete(.tap(fingers: 3)))
        } else if dur > maxDur && dur <= 1.5 * maxDur && sessionWorstDisp <= maxMove {
            events.append(.nearMiss(.tap(fingers: 3), .tapMaxDuration))
        } else if sessionWorstDisp > maxMove && sessionWorstDisp <= 1.5 * maxMove && dur <= maxDur {
            events.append(.nearMiss(.tap(fingers: 3), .tapMaxMovementMM))
        }
    }

    private func currentCentroid(_ frame: TouchFrame) -> SIMD2<Double> {
        var c = SIMD2<Double>()
        for t in frame.touches { c += SIMD2(t.x * w, t.y * h) }
        return frame.touches.isEmpty ? c : c / Double(frame.touches.count)
    }

    private func clearSession() {
        states.removeAll()
        maxCount = 0
        downTimes.removeAll()
        firstDownT = 0
        sessionWorstDisp = 0
        thirdDownT = nil
        centroidAt3 = nil
        lockAxis = nil
        swipeEmitted = false
        maxNegDy = 0
        activeContinuous = nil
        prevCentroid = SIMD2()
        edgeMode = .none
        edgeTouchID = -1
        pendingTip = nil
        clicked = false
        touchCount = 0
    }
}
