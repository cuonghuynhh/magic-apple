import ServiceManagement
import os

enum LaunchAtLogin {
    private static let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "launchatlogin")
    /// LaunchAgent inside the app bundle — doubles as a crash-restart
    /// watchdog (KeepAlive on abnormal exit).
    private static let agent = SMAppService.agent(plistName: "dev.magicapple.MagicApple.agent.plist")

    /// The user's launch-at-login choice, persisted so a lost/removed
    /// registration can be re-applied on the next launch.
    private static let prefs = UserDefaults(suiteName: "dev.magicapple.MagicApple.prefs")
    private static let intentKey = "launchAtLogin"

    static var enabled: Bool {
        agent.status == .enabled
    }

    static func set(_ on: Bool) {
        prefs?.set(on, forKey: intentKey)
        do {
            if on { try agent.register() }
            else { try agent.unregister() }
        } catch {
            logger.error("SMAppService failed: \(error.localizedDescription, privacy: .public)")
        }
        if !on {
            // unregister() only drops the BTM registration — a job that
            // was loaded out-of-band (launchctl bootstrap by the install
            // script) stays loaded and would keep the KeepAlive watchdog
            // alive. Remove it; if we are its child we go with it.
            let uid = getuid()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "sleep 0.5; launchctl bootout gui/\(uid)/dev.magicapple.MagicApple.agent"]
            try? p.run()
            if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
                == "dev.magicapple.MagicApple.agent" {
                exit(0)
            }
        }
    }

    /// Re-apply the persisted intent when the registration was lost
    /// (e.g. the job was bootout'd before a bundle replace and the user
    /// later toggled state can't be told apart from a stale submission).
    static func repairIfNeeded() {
        guard prefs?.bool(forKey: intentKey) == true, agent.status != .enabled else { return }
        set(true)
        logger.notice("re-registered agent from persisted launch-at-login intent")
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
