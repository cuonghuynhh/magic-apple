import AppKit

// `--refresh-login-item`: re-register the LaunchAgent from outside the
// agent job (updates the BTM job's stale LWCR after the bundle was
// replaced) and exit — no app, no hand-off, no single-instance guard.
if CommandLine.arguments.contains("--refresh-login-item") {
    LaunchAtLogin.refreshFromCLI()
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
