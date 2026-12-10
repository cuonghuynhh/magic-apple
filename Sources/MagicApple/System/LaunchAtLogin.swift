import ServiceManagement
import os

enum LaunchAtLogin {
    private static let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "launchatlogin")
    /// LaunchAgent inside the app bundle — doubles as a crash-restart
    /// watchdog (KeepAlive on abnormal exit).
    private static let agent = SMAppService.agent(plistName: "dev.magicapple.MagicApple.agent.plist")

    static var enabled: Bool {
        agent.status == .enabled
    }

    static func set(_ on: Bool) {
        do {
            if on { try agent.register() }
            else { try agent.unregister() }
        } catch {
            logger.error("SMAppService failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Re-submit the agent registration. Needed after the app bundle is
    /// replaced (update/reinstall): the submitted job keeps a stale BTM
    /// reference and its spawn fails with EX_CONFIG until re-registered.
    static func refresh() {
        do {
            try agent.unregister()
            try agent.register()
            logger.notice("agent re-registered (stale submission refreshed)")
        } catch {
            logger.error("agent refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// One-time move from the old main-app login item to the agent.
    static func migrateIfNeeded() {
        guard SMAppService.mainApp.status == .enabled else { return }
        do { try SMAppService.mainApp.unregister() } catch {
            logger.error("mainApp unregister failed: \(error.localizedDescription, privacy: .public)")
        }
        set(true)
        logger.notice("migrated launch-at-login from mainApp to LaunchAgent")
    }
}
