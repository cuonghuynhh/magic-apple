import Foundation
import PrivateBridge

/// Shares one SMC sensor pass between the Touch Bar temperatures widget and
/// the fan controller — both poll at 1 Hz, this caches for 0.5 s.
final class TempsProvider {
    static let shared = TempsProvider()
    private var lock = NSLock()
    private var cached = PBTemps()
    private var cachedAt = Date.distantPast

    func current() -> PBTemps {
        lock.lock()
        defer { lock.unlock() }
        if Date().timeIntervalSince(cachedAt) > 0.5 {
            cached = PBSensorsRead()
            cachedAt = Date()
        }
        return cached
    }
}
