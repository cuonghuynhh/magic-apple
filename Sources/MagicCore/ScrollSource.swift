import Foundation

public enum ScrollSource { case trackpad, mouse }

/// Tells trackpad scrolls from mouse scrolls inside a CGEvent tap.
/// Magic Mouse scroll events are continuous with phases just like a
/// trackpad, so continuity alone can't discriminate: attribution is
/// "was a trackpad touched when this scroll sequence began?", decided
/// at phase began/mayBegin and held through changed/ended/momentum.
public struct ScrollSourceClassifier {
    public private(set) var source: ScrollSource?

    public init() {}

    /// scrollPhase bits: 1 began, 2 stationary, 4 changed, 8 ended,
    /// 16 cancelled, 32 mayBegin. momentumPhase: 1 begin, 2 continue, 3 end.
    public mutating func classify(isContinuous: Bool, scrollPhase: Int,
                                  momentumPhase: Int,
                                  trackpadTouched: Bool) -> ScrollSource {
        if !isContinuous {                       // real wheel: one-shot ticks
            source = nil
            return .mouse
        }
        if scrollPhase == 1 || scrollPhase == 32 { // new sequence: decide now
            let s: ScrollSource = trackpadTouched ? .trackpad : .mouse
            source = s
            return s
        }
        if scrollPhase != 0 || momentumPhase != 0, let source {
            return source                        // mid/momentum: keep it
        }
        let s: ScrollSource = trackpadTouched ? .trackpad : .mouse
        source = s                               // phase-0 or no stored source
        return s
    }
}

/// The scroll deltas a CGEvent carries — the unit of work for a reposted
/// event. Continuous mouse scrolls can't be edited in place (delivery
/// recomputes deltas from the embedded IOHIDEvent), so the tap swallows
/// the original and reposts a synthetic event carrying these values.
public struct ScrollFields: Equatable {
    public var delta1: Int64
    public var delta2: Int64
    public var fixed1: Double
    public var fixed2: Double
    public var point1: Int64
    public var point2: Int64
    public var phase: Int64
    public var momentum: Int64

    public init(delta1: Int64 = 0, delta2: Int64 = 0,
                fixed1: Double = 0, fixed2: Double = 0,
                point1: Int64 = 0, point2: Int64 = 0,
                phase: Int64 = 0, momentum: Int64 = 0) {
        self.delta1 = delta1
        self.delta2 = delta2
        self.fixed1 = fixed1
        self.fixed2 = fixed2
        self.point1 = point1
        self.point2 = point2
        self.phase = phase
        self.momentum = momentum
    }
}

public enum ScrollRewrite {
    /// Negates the enabled axes' deltas; phase/momentum pass through.
    public static func rewrite(_ f: ScrollFields, invertV: Bool, invertH: Bool) -> ScrollFields {
        var o = f
        if invertV { o.delta1 = -f.delta1; o.fixed1 = -f.fixed1; o.point1 = -f.point1 }
        if invertH { o.delta2 = -f.delta2; o.fixed2 = -f.fixed2; o.point2 = -f.point2 }
        return o
    }
}
