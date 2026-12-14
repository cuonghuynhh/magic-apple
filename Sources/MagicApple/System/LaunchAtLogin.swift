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
    /// Build identity recorded after each successful register — the BTM
    /// job's LWCR binds the binary from registration time, so a newer
    /// build with an older stamp means the job will fail EX_CONFIG.
    private static let stampKey = "agentRegisteredStamp"

    static var intent: Bool { prefs?.bool(forKey: intentKey) == true }
    static var registeredStamp: String? { prefs?.string(forKey: stampKey) }

    static var currentStamp: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let mtime = ((try? FileManager.default.attributesOfItem(
            atPath: Bundle.main.executablePath ?? "")[.modificationDate]) as? Date)?
            .timeIntervalSince1970 ?? 0
        return "\(version)-\(Int(mtime))"
    }

    /// `--refresh-login-item` CLI mode (handled in main.swift before any
    /// app setup): re-register the agent so the BTM job's LWCR binds THIS
    /// binary. Must run from a process outside the agent job —
    /// unregister() kills the job's children.
    static func refreshFromCLI() {
        guard intent else {
            logger.notice("--refresh-login-item: intent off — nothing to do")
            return
        }
        refresh()
    }

    static var enabled: Bool {
        agent.status == .enabled
    }

    static func set(_ on: Bool) {
        prefs?.set(on, forKey: intentKey)
        if !on,
           ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
               == "dev.magicapple.MagicApple.agent" {
            // unregister() tears down an smd-submitted job and kills its
            // children — us. Arm a relauncher spawned by launchd itself
            // (asuser), outside the job being torn down, that waits for
            // the teardown then re-opens the app unmonitored. (If we are
            // a bootstrapped child we survive unregister and the extra
            // instance exits via the single-instance guard.)
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            relaunch.arguments = ["asuser", "\(getuid())", "/bin/sh", "-c",
                                  "sleep 3; open \(Bundle.main.bundleURL.path)"]
            try? relaunch.run()
        }
        do {
            if on { try agent.register() }
            else { try agent.unregister() }
            if on { prefs?.set(currentStamp, forKey: stampKey) }
        } catch {
            logger.error("SMAppService failed: \(error.localizedDescription, privacy: .public)")
        }
        // Toggling OFF must never quit the app. A bootstrapped job stays
        // loaded after unregister and may keep watching this session —
        // harmless, and gone at logout; the install script honours
        // intent=0 (no bootstrap).
    }

    /// Re-apply the persisted intent only when the registration was
    /// actually removed (.notRegistered). .requiresApproval means the
    /// user disabled it in System Settings → Login Items; .notFound
    /// means the plist isn't visible to BTM — either way re-registering
    /// on every launch would fight the user's choice and spam the
    /// "login item added" notification.
    static func repairIfNeeded() {
        guard prefs?.bool(forKey: intentKey) == true else { return }
        switch agent.status {
        case .enabled:
            return
        case .notRegistered:
            set(true)
            logger.notice("re-registered agent from persisted launch-at-login intent")
        default:
            logger.notice("launch-at-login intent is on but agent status is \(agent.status.rawValue) — not re-registering")
        }
    }

    /// Re-submit the agent registration. Needed after the app bundle is
    /// replaced (update/reinstall): the submitted job keeps a stale BTM
    /// reference and its spawn fails with EX_CONFIG until re-registered.
    static func refresh() {
        do {
            try agent.unregister()
            try agent.register()
            prefs?.set(currentStamp, forKey: stampKey)
            logger.notice("agent re-registered (stale submission refreshed, stamp=\(currentStamp, privacy: .public))")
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
