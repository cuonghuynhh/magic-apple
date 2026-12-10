import Foundation

/// Where a listening-mode icon comes from, as written in
/// listening-mode-icons.json ("asset:FW/name", "privateSymbol:name",
/// "symbol:name", "text:string").
public enum ModeIconSource: Equatable {
    case asset(framework: String, name: String)
    case privateSymbol(String)
    case symbol(String)
    case text(String)

    public init?(_ s: String) {
        if s.hasPrefix("asset:") {
            let rest = String(s.dropFirst(6))
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            self = .asset(framework: String(rest[..<slash]),
                          name: String(rest[rest.index(after: slash)...]))
        } else if s.hasPrefix("privateSymbol:") {
            self = .privateSymbol(String(s.dropFirst(14)))
        } else if s.hasPrefix("symbol:") {
            self = .symbol(String(s.dropFirst(7)))
        } else if s.hasPrefix("text:") {
            self = .text(String(s.dropFirst(5)))
        } else {
            return nil
        }
    }

    /// Compact description for logging.
    public var desc: String {
        switch self {
        case .asset(let fw, let name): return "asset:\(fw)/\(name)"
        case .privateSymbol(let n): return "privateSymbol:\(n)"
        case .symbol(let n): return "symbol:\(n)"
        case .text(let t): return "text:\(t)"
        }
    }
}

/// Parsed listening-mode-icons.json: per-product source lists over a
/// "default" section. A user-supplied file merges over the bundled one
/// (its entries replace the bundled ones for the same product/mode).
public struct ModeIconTable {
    /// product key ("default" or e.g. "0x201B") → mode key → sources
    private var entries: [String: [String: [ModeIconSource]]] = [:]

    public init(bundle: Data?, user: Data?) {
        merge(Self.parse(bundle))
        merge(Self.parse(user))
    }

    private mutating func merge(_ other: [String: [String: [ModeIconSource]]]) {
        for (scope, modes) in other {
            for (mode, list) in modes { entries[scope, default: [:]][mode] = list }
        }
    }

    private static func parse(_ data: Data?) -> [String: [String: [ModeIconSource]]] {
        guard let data,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        var out: [String: [String: [ModeIconSource]]] = [:]
        func put(_ scope: String, _ modes: Any?) {
            guard let modes = modes as? [String: [String]] else { return }
            for (mode, list) in modes where ListeningMode(modeKey: mode) != nil {
                out[scope, default: [:]][mode] = list.compactMap(ModeIconSource.init)
            }
        }
        put("default", root["default"])
        if let products = root["products"] as? [String: Any] {
            for (key, v) in products { put(key, v) }
        }
        return out
    }

    /// Ordered candidates: the product's list first, then the default
    /// list — the first source that loads wins. Empty → no icon.
    public func sources(productID: Int, mode: ListeningMode) -> [ModeIconSource] {
        let key = String(format: "0x%04X", productID)
        let mk = mode.modeKey
        let product = entries[key]?[mk] ?? []
        let fallback = entries["default"]?[mk] ?? []
        return product + fallback
    }
}

extension ListeningMode {
    /// JSON key used in listening-mode-icons.json.
    public var modeKey: String {
        switch self {
        case .off: return "off"
        case .noiseCancellation: return "noiseCancellation"
        case .transparency: return "transparency"
        case .adaptive: return "adaptive"
        }
    }

    public init?(modeKey: String) {
        guard let m = Self.allCases.first(where: { $0.modeKey == modeKey }) else { return nil }
        self = m
    }
}
