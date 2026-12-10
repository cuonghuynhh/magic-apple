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

    public init(version: Int, bindings: [Binding], touchBar: [TouchBarWidget], calibrationEnabled: Bool) {
        self.version = version
        self.bindings = bindings
        self.touchBar = touchBar
        self.calibrationEnabled = calibrationEnabled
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
