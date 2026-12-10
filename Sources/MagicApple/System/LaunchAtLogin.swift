import ServiceManagement
import os

enum LaunchAtLogin {
    private static let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "launchatlogin")

    static var enabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            logger.error("SMAppService failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
