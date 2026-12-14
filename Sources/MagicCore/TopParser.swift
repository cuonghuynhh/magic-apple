import Foundation

public struct ProcSample: Equatable, Codable {
    public var pid: Int32
    public var name: String
    public var memMB: Double
    public var cmprsMB: Double
    /// nil when top was run without `-stats uid`.
    public var uid: Int32?

    public init(pid: Int32, name: String, memMB: Double, cmprsMB: Double,
                uid: Int32? = nil) {
        self.pid = pid
        self.name = name
        self.memMB = memMB
        self.cmprsMB = cmprsMB
        self.uid = uid
    }

    /// Ranking heuristic: phys_footprint. MEM already includes
    /// compressed/swapped pages — adding cmprsMB double counts.
    public var cost: Double { memMB }

    /// System daemon: runs as root/system account (< 501), or named in the
    /// watchlist regardless of uid.
    public func isSystem(watchlist: Set<String>) -> Bool {
        if let uid, uid < 501 { return true }
        return watchlist.contains(name)
    }
}

/// Parses `top -l 1 -o mem -stats pid,command,mem,cmprs[,uid]` output.
/// MEM/CMPRS carry a K/M/G/T/B suffix and a possible trailing `+`/`-`;
/// COMMAND is width-truncated and may contain spaces and unbalanced
/// parens ("Zalo Helper (GPU"), so columns are split from the right:
/// [pid] [name…] [mem] [cmprs] [uid?].
public enum TopParser {
    public static func parse(_ text: String) -> [ProcSample] {
        var out: [ProcSample] = []
        for line in text.split(separator: "\n") {
            var fields = line.split(whereSeparator: { $0 == " " }).map(String.init)
            guard fields.count >= 4, Int32(fields[0]) != nil else { continue }
            let pid = Int32(fields[0])!
            fields.removeFirst()
            var uid: Int32?
            var tail = fields.removeLast()
            if parseMem(tail) == nil {
                // no mem suffix → it's the uid column; cmprs sits before it
                uid = Int32(tail)
                guard let prev = fields.popLast() else { continue }
                tail = prev
            }
            guard let cmprs = parseMem(tail),
                  let memStr = fields.popLast(),
                  let mem = parseMem(memStr),
                  !fields.isEmpty else { continue }
            out.append(ProcSample(pid: pid, name: fields.joined(separator: " "),
                                  memMB: mem, cmprsMB: cmprs, uid: uid))
        }
        return out
    }

    /// "6705M" → 6705 MB, "25.4G" → 26009.6 MB, "512K", "700B"; +/- suffix ok.
    private static func parseMem(_ s: String) -> Double? {
        var t = s
        if t.hasSuffix("+") || t.hasSuffix("-") { t = String(t.dropLast()) }
        guard let unit = t.last, unit.isLetter,
              let v = Double(t.dropLast()) else { return nil }
        switch unit {
        case "B": return v / 1024 / 1024
        case "K": return v / 1024
        case "M": return v
        case "G": return v * 1024
        case "T": return v * 1024 * 1024
        default: return nil
        }
    }
}
