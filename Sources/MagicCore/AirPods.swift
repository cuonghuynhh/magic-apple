/// AirPods listening modes as exposed by the Core Audio 'lstm' property.
/// Verified on hardware: 1=off, 2=noise cancellation, 3=transparency,
/// 4=adaptive.
public enum ListeningMode: Int, Codable, CaseIterable {
    case off = 1
    case noiseCancellation = 2
    case transparency = 3
    case adaptive = 4

    /// Status-menu title.
    public var title: String {
        switch self {
        case .off: return "Tắt"
        case .noiseCancellation: return "Chống ồn"
        case .transparency: return "Xuyên âm"
        case .adaptive: return "Thích ứng"
        }
    }

    /// Touch Bar cap label (English — cap labels in the bar are English).
    public var touchBarCap: String {
        switch self {
        case .off: return "OFF"
        case .noiseCancellation: return "NOISE CANCEL"
        case .transparency: return "TRANSPARENCY"
        case .adaptive: return "ADAPTIVE"
        }
    }

    /// Supported modes from the 'lsms' bitmask: Off is always supported,
    /// bit i (0-based) means mode i+2. Mask 0 (or unreadable) → all modes.
    public static func supportedModes(mask: UInt32) -> [ListeningMode] {
        if mask == 0 { return allCases }
        var out: [ListeningMode] = [.off]
        for bit in 0..<3 where mask & (1 << bit) != 0 {
            if let m = ListeningMode(rawValue: bit + 2) { out.append(m) }
        }
        return out
    }
}

public enum ListeningModeCycle {
    /// Next mode in Off→NC→Transparency→Adaptive order restricted to
    /// `cycle`. If `current` isn't in the set, returns the first element;
    /// an empty set falls back to `current`.
    public static func next(current: ListeningMode, cycle: [ListeningMode]) -> ListeningMode {
        let set = ListeningMode.allCases.filter { cycle.contains($0) }
        guard let first = set.first else { return current }
        guard let i = set.firstIndex(of: current) else { return first }
        return set[(i + 1) % set.count]
    }
}

/// SF Symbol candidates per Bluetooth product ID. The app verifies each
/// name with NSImage(systemSymbolName:) and falls back down the chain.
public enum AirPodsSymbol {
    /// Ordered candidates; the first entry is the preferred name.
    public static func symbols(productID: Int) -> [String] {
        switch productID {
        case 0x2002, 0x200F:                            // AirPods 1, 2
            return ["airpods"]
        case 0x2013:                                    // AirPods 3
            return ["airpods.gen3", "airpods"]
        case 0x201B:                                    // AirPods 4 / 4 ANC
            return ["airpods.gen4", "airpods.gen3", "airpods"]
        case 0x200E, 0x2014, 0x2024:                    // AirPods Pro 1/2 (incl. USB-C)
            return ["airpodspro", "airpods"]
        case 0x200A:                                    // AirPods Max
            return ["airpodsmax", "airpods"]
        case 0x2018, 0x2017, 0x201A:                    // Beats Studio Buds / Fit Pro / Powerbeats Pro
            return ["beats.studiobuds", "airpods"]
        default:
            return ["airpods"]
        }
    }

    /// Preferred symbol name for the product.
    public static func name(productID: Int) -> String {
        symbols(productID: productID)[0]
    }
}

/// Global hotkeys for AirPods listening modes. All optional except the
/// default cycle shortcut ⌃⌥N.
public struct AirPodsHotkeys: Codable, Equatable {
    public var cycle: KeyShortcut?
    public var off: KeyShortcut?
    public var noiseCancellation: KeyShortcut?
    public var transparency: KeyShortcut?
    public var adaptive: KeyShortcut?

    public init(cycle: KeyShortcut? = KeyShortcut(keyCode: 45, modifiers: [.control, .option]),
                off: KeyShortcut? = nil,
                noiseCancellation: KeyShortcut? = nil,
                transparency: KeyShortcut? = nil,
                adaptive: KeyShortcut? = nil) {
        self.cycle = cycle
        self.off = off
        self.noiseCancellation = noiseCancellation
        self.transparency = transparency
        self.adaptive = adaptive
    }
}

extension KeyShortcut {
    /// A shortcut needs ≥1 modifier unless the key is F1–F20.
    public var isValid: Bool {
        if !modifiers.isEmpty { return true }
        return Self.functionKeys.contains(keyCode)
    }

    /// Carbon keyCodes for F1…F20.
    public static let functionKeys: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, // F1–F10
        103, 111, 105, 107, 113, 106, 64, 79, 80, 90, // F11–F20
    ]

    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "␣", 50: "`",
        51: "⌫", 53: "⎋", 76: "↩", 96: "F5", 97: "F6", 98: "F7",
        99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13",
        106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        114: "?", 115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘",
        120: "F2", 121: "⇟", 122: "F1", 123: "←", 124: "→", 125: "↓",
        126: "↑", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    /// e.g. "⌃⌥N", "⌘⇧F5", "F5".
    public var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Self.keyNames[keyCode] ?? "key\(keyCode)")
    }
}

/// Dock tray capacity when the AirPods item is visible on the Touch Bar.
/// The tray holds N + 0.5 icon slots (half-icon cue); giving room to the
/// AirPods item removes whole 32 pt slots.
public enum AirPodsDockLayout {
    public static let fullSlots = 9.5
    public static let iconSlot: Double = 32

    /// airPodsWidth 0 → 9.5 slots; ~80–112 pt item → 6.5 slots.
    public static func slots(airPodsWidth: Double) -> Double {
        guard airPodsWidth > 0 else { return fullSlots }
        let used = (airPodsWidth / iconSlot).rounded()
        return max(0.5, fullSlots - used)
    }
}
