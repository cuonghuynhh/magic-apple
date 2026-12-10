import AppKit

final class BTTWatcher {
    static let bundleID = "com.hegenberg.BetterTouchTool"
    private(set) var isRunning: Bool
    var onChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []

    init() {
        isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                        object: nil, queue: .main) { [weak self] note in
            self?.check(note)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                        object: nil, queue: .main) { [weak self] note in
            self?.check(note)
        })
    }

    private func check(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == Self.bundleID else { return }
        let running = note.name == NSWorkspace.didLaunchApplicationNotification
        if running != isRunning {
            isRunning = running
            onChange?(running)
        }
    }
}
