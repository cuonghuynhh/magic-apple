public enum Side: String, Codable { case left, right }
public enum Direction: String, Codable { case up, down, left, right }
public enum Edge: String, Codable { case left, right }

public enum Trigger: Codable, Hashable {
    case tap(fingers: Int)
    case click(fingers: Int)
    case tipTap(side: Side)
    case swipe(fingers: Int, direction: Direction)
    case edgeSlide(edge: Edge, fingers: Int)
    case horizontalDrag(fingers: Int)
}

public enum Modifier: String, Codable { case command, option, control, shift }

public struct KeyShortcut: Codable, Hashable {
    public var keyCode: UInt16
    public var modifiers: Set<Modifier>
    public init(keyCode: UInt16, modifiers: Set<Modifier>) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public enum Action: Codable, Hashable {
    case middleClick
    case keyShortcut(KeyShortcut)
    case openApp(bundleID: String)
    case volumeSlider
    case tabScrub
}

public struct Binding: Codable, Hashable {
    public var trigger: Trigger
    public var actions: [Action]
    public var enabled: Bool
    public init(trigger: Trigger, actions: [Action], enabled: Bool = true) {
        self.trigger = trigger
        self.actions = actions
        self.enabled = enabled
    }
}

public enum TouchBarWidget: Codable, Hashable {
    case dateTime(format: String)
    case batteryRemaining
    case airPods
    case dock
    case temperatures
}

public struct AppConfig: Codable, Equatable {
    public var version: Int
    public var bindings: [Binding]
    public var touchBar: [TouchBarWidget]
    public var calibrationEnabled: Bool
    /// Volume slider gain at low speed; full range ≈ height/base mm of travel.
    public var volumeGain: Double
    /// Volume slider gain at ≥150 mm/s (flicks travel further).
    public var volumeMaxGain: Double
    /// 4-finger click must press this much harder than the resting contact
    /// area (sizeSum/baseline). 1.0 disables the force check.
    public var fourFingerClickForceRatio: Double
    public var fanMode: FanMode
    public var airPodsHotkeys: AirPodsHotkeys
    /// Mouse-only scroll inversion (trackpads untouched; macOS
    /// "Natural scrolling" stays as-is).
    public var scrollInvertVertical: Bool
    public var scrollInvertHorizontal: Bool

    public init(version: Int, bindings: [Binding], touchBar: [TouchBarWidget], calibrationEnabled: Bool,
                volumeGain: Double = 1.25, volumeMaxGain: Double = 2.0,
                fourFingerClickForceRatio: Double = 1.12, fanMode: FanMode = .apple,
                airPodsHotkeys: AirPodsHotkeys = AirPodsHotkeys(),
                scrollInvertVertical: Bool = false, scrollInvertHorizontal: Bool = false) {
        self.version = version
        self.bindings = bindings
        self.touchBar = touchBar
        self.calibrationEnabled = calibrationEnabled
        self.volumeGain = volumeGain
        self.volumeMaxGain = volumeMaxGain
        self.fourFingerClickForceRatio = fourFingerClickForceRatio
        self.fanMode = fanMode
        self.airPodsHotkeys = airPodsHotkeys
        self.scrollInvertVertical = scrollInvertVertical
        self.scrollInvertHorizontal = scrollInvertHorizontal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        bindings = try c.decode([Binding].self, forKey: .bindings)
        touchBar = try c.decode([TouchBarWidget].self, forKey: .touchBar)
        calibrationEnabled = try c.decode(Bool.self, forKey: .calibrationEnabled)
        volumeGain = try c.decodeIfPresent(Double.self, forKey: .volumeGain) ?? 1.25
        volumeMaxGain = try c.decodeIfPresent(Double.self, forKey: .volumeMaxGain) ?? 2.0
        let ratio = try c.decodeIfPresent(Double.self, forKey: .fourFingerClickForceRatio) ?? 1.12
        fourFingerClickForceRatio = min(max(ratio, 1.0), 2.0)
        fanMode = try c.decodeIfPresent(FanMode.self, forKey: .fanMode) ?? .apple
        airPodsHotkeys = try c.decodeIfPresent(AirPodsHotkeys.self, forKey: .airPodsHotkeys)
            ?? AirPodsHotkeys()
        scrollInvertVertical = try c.decodeIfPresent(Bool.self, forKey: .scrollInvertVertical) ?? false
        scrollInvertHorizontal = try c.decodeIfPresent(Bool.self, forKey: .scrollInvertHorizontal) ?? false
    }

    /// Migrates a decoded config to the current version. v2 adds the
    /// temperatures widget after the dock; v3 adds the AirPods widget
    /// right after the battery.
    public static func migrated(_ cfg: AppConfig) -> AppConfig {
        var c = cfg
        if c.version < 2 {
            if !c.touchBar.contains(.temperatures) {
                if let i = c.touchBar.firstIndex(of: .dock) {
                    c.touchBar.insert(.temperatures, at: i + 1)
                } else {
                    c.touchBar.append(.temperatures)
                }
            }
            c.version = 2
        }
        if c.version < 3 {
            if !c.touchBar.contains(.airPods) {
                if let i = c.touchBar.firstIndex(of: .batteryRemaining) {
                    c.touchBar.insert(.airPods, at: i + 1)
                } else if let i = c.touchBar.firstIndex(of: .dock) {
                    c.touchBar.insert(.airPods, at: i)
                } else {
                    c.touchBar.append(.airPods)
                }
            }
            c.version = 3
        }
        return c
    }

    public static let `default` = AppConfig(
        version: 3,
        bindings: [
            Binding(trigger: .tap(fingers: 3), actions: [.middleClick]),
            Binding(trigger: .click(fingers: 4), actions: [.keyShortcut(KeyShortcut(keyCode: 13, modifiers: [.command]))]),
            Binding(trigger: .tipTap(side: .left), actions: [.keyShortcut(KeyShortcut(keyCode: 123, modifiers: [.option, .command]))]),
            Binding(trigger: .tipTap(side: .right), actions: [.keyShortcut(KeyShortcut(keyCode: 124, modifiers: [.option, .command]))]),
            Binding(trigger: .edgeSlide(edge: .left, fingers: 1), actions: [.volumeSlider]),
            Binding(trigger: .swipe(fingers: 3, direction: .down), actions: [.openApp(bundleID: "com.apple.finder")]),
            Binding(trigger: .horizontalDrag(fingers: 3), actions: [.tabScrub]),
        ],
        touchBar: [.dateTime(format: "EEE dd/MM h:mm a"), .batteryRemaining, .airPods, .dock, .temperatures],
        calibrationEnabled: true
    )
}

public enum TouchBarDateParts {
    public static let defaultFormat = "EEE dd/MM h:mm a"
    /// Splits a dateTime format into (capLabelFormat, valueFormat) for the
    /// two-line Touch Bar style. The stock format becomes `EEE dd/MM` over
    /// `h:mm a`; any other format is shown as the value with no label.
    public static func split(format: String) -> (label: String, value: String) {
        if format == defaultFormat { return ("EEE dd/MM", "h:mm a") }
        return ("", format)
    }
}

public enum BatteryText {
    public enum Remaining: Equatable {
        case unlimited   // on AC power
        case unknown     // estimating
        case seconds(Int)
    }
    /// Small-cap label for the battery widget: `1H15M`, `45M`, `∞`, `…`.
    public static func label(_ r: Remaining) -> String {
        switch r {
        case .unlimited: return "∞"
        case .unknown: return "…"
        case .seconds(let s):
            let total = max(s, 0)
            let h = total / 3600, m = (total % 3600) / 60
            return h > 0 ? "\(h)H\(String(format: "%02d", m))M" : "\(m)M"
        }
    }
}
