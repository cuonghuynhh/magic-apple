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
    case dock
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
    /// Force threshold (0…1 within a stage) for the 4-finger click to fire.
    public var fourFingerClickForce: Double

    public init(version: Int, bindings: [Binding], touchBar: [TouchBarWidget], calibrationEnabled: Bool,
                volumeGain: Double = 1.25, volumeMaxGain: Double = 3.0,
                fourFingerClickForce: Double = 0.5) {
        self.version = version
        self.bindings = bindings
        self.touchBar = touchBar
        self.calibrationEnabled = calibrationEnabled
        self.volumeGain = volumeGain
        self.volumeMaxGain = volumeMaxGain
        self.fourFingerClickForce = fourFingerClickForce
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        bindings = try c.decode([Binding].self, forKey: .bindings)
        touchBar = try c.decode([TouchBarWidget].self, forKey: .touchBar)
        calibrationEnabled = try c.decode(Bool.self, forKey: .calibrationEnabled)
        volumeGain = try c.decodeIfPresent(Double.self, forKey: .volumeGain) ?? 1.25
        volumeMaxGain = try c.decodeIfPresent(Double.self, forKey: .volumeMaxGain) ?? 3.0
        fourFingerClickForce = try c.decodeIfPresent(Double.self, forKey: .fourFingerClickForce) ?? 0.5
    }

    public static let `default` = AppConfig(
        version: 1,
        bindings: [
            Binding(trigger: .tap(fingers: 3), actions: [.middleClick]),
            Binding(trigger: .click(fingers: 4), actions: [.keyShortcut(KeyShortcut(keyCode: 13, modifiers: [.command]))]),
            Binding(trigger: .tipTap(side: .left), actions: [.keyShortcut(KeyShortcut(keyCode: 123, modifiers: [.option, .command]))]),
            Binding(trigger: .tipTap(side: .right), actions: [.keyShortcut(KeyShortcut(keyCode: 124, modifiers: [.option, .command]))]),
            Binding(trigger: .edgeSlide(edge: .left, fingers: 1), actions: [.volumeSlider]),
            Binding(trigger: .swipe(fingers: 3, direction: .down), actions: [.openApp(bundleID: "com.apple.finder")]),
            Binding(trigger: .horizontalDrag(fingers: 3), actions: [.tabScrub]),
        ],
        touchBar: [.dateTime(format: "EEE dd/MM h:mm a"), .batteryRemaining, .dock],
        calibrationEnabled: true
    )
}
