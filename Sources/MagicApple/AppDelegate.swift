import AppKit
import MagicCore
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
    private var mt: MultitouchService?
    private var config = AppConfig.default
    private var thresholds = Thresholds.default

    func applicationDidFinishLaunching(_ notification: Notification) {
        let debug = UserDefaults(suiteName: "dev.magicapple.MagicApple")?.bool(forKey: "debugGestures") ?? false
        let mt = MultitouchService(
            config: { self.config },
            thresholds: { _ in self.thresholds },
            onEvents: { key, _, events in
                if debug {
                    Logger(subsystem: "dev.magicapple.MagicApple", category: "app")
                        .notice("\(key, privacy: .public): \(String(describing: events), privacy: .public)")
                }
            })
        mt.start()
        self.mt = mt
        if debug { logger.notice("devices: \(mt.deviceSummaries.joined(separator: "; "), privacy: .public)") }
    }

    func applicationWillTerminate(_ notification: Notification) {
        mt?.stop()
    }
}
