# MagicApple

macOS menu-bar app replacing a personal BetterTouchTool setup: trackpad
gestures (taps, clicks, TipTaps, edge volume slider, 3-finger tab scrub),
custom Touch Bar, self-calibrating thresholds. No third-party deps.

## Environment caveat (IMPORTANT)

This machine has only Command Line Tools (no Xcode). Its
`PackageDescription.swiftmodule` ships **stale `*.private.swiftinterface`
files from Swift 5.10** (dated Feb 2024) that shadow the current public
interface, so manifests compiled by the stock `/usr/bin/swift` fail to link.
They are root-owned and cannot be removed without sudo.

Workaround already in place: `~/fake-clt/usr` mirrors the toolchain —
binaries are copied, everything else is symlinked back except
`usr/lib/swift/pm`, which is a real copy with the stale
`*.private.swiftinterface` files removed, plus a
`usr/lib/swift-6.2/macosx/lib_TestingInterop.dylib` symlink.

Use `~/fake-clt/usr/bin/swift` instead of `swift` everywhere:

```sh
~/fake-clt/usr/bin/swift build
~/fake-clt/usr/bin/swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks
```

The extra `-F` on `swift test` is required so the generated test-runner
module can `import Testing` (the `swift-testing` framework lives in
`.../Library/Developer/Frameworks`, outside the SDK search path). The test
target's `linkerSettings` in `Package.swift` already carry the matching
`-F`/`-rpath` so the test bundle links and loads `Testing.framework`.

If `xcode-select -p` points at an `/Applications/Xcode.app` whose SDK is newer than
the CLT toolchain ("this SDK is not supported"), prefix commands with
`DEVELOPER_DIR=/Library/Developer/CommandLineTools`.

Run the app: `.build/debug/MagicApple`
Debug gesture logging: `defaults write dev.magicapple.MagicApple debugGestures -bool YES`

Private frameworks (MultitouchSupport, DFRFoundation) are loaded at runtime
via `dlopen` in `Sources/PrivateBridge`; they are never linked. Missing
symbols must disable the feature, never crash.

## Build / install

```sh
scripts/make-signing-cert.sh     # one-time: self-signed "MagicApple Local Signing" in login keychain
scripts/build-app.sh             # release build → build/MagicApple.app, codesigned (--options runtime)
scripts/build-app.sh --install   # + install to /Applications and launch
```

If the signing identity isn't trusted, `build-app.sh` falls back to ad-hoc
signing with a warning. `make-signing-cert.sh` prints the manual
`security add-trusted-cert` command if its non-interactive trust fails.

## Debug flags

- `defaults write dev.magicapple.MagicApple.prefs debugGestures -bool YES` — device enumeration, DFR symbol resolution, frame-rate-while-touching logs (subsystem `dev.magicapple.MagicApple`, `log show/stream`). NOTE: the suite is `.prefs` — `UserDefaults(suiteName: bundleID)` is invalid for bundled apps. With debugGestures on, gesture events log at `.notice` (persisted for bug reports; per-frame `continuousChanged` omitted) and the fan debug line is throttled (on auto↔manual change, ≥200 rpm drift, else every 30 s).
- `--touchbar-cycle` — presents the Touch Bar, minimizes at +2 s, re-presents at +3.5 s (verify with `screencapture -b`). Debug builds only (`#if DEBUG`).
- `--touchbar-glow-demo` — synthetic temps through the real applyTemps path to exercise the thermal glow (prints levels/trends). `--temps-trace` — prints live glow state each second on the real sensor path. Debug builds only.
- `--charge-demo` — synthetic power samples through the real ChargeService path (5 V contract fallback → healthy → overload); prints snapshot lines + events to stdout. Debug builds only.
- `--memory-demo` — synthetic MemorySamples through the real MemoryService with a throwaway learner dir (Docker pressure → fseventsd 25 GB leak → simulated restart TP → detail window). Debug builds only.
- Memory monitor: `MemoryService` samples `vm.swapusage`, `kern.memorystatus_vm_pressure_level`, and `top -l 1 -o mem -n 40 -stats pid,command,mem,cmprs,uid` (cost = MEM/phys_footprint, which already includes compressed + swapped pages — CMPRS is parsed but never added) on a utility-queue DispatchSourceTimer every 10 min (leeway 60 s; another intentional polling timer) + once ~60 s after launch and ~30 s after wake. `MemoryMonitor`/`MemoryLearner` (MagicCore) flag system-daemon leaks (learned per-boot thresholds + 6 h trends — history is per-boot and resets on display changes, no evaluation before 2 h uptime, and each time-half of the window must slope >50 MB/h so a step-then-flat isn't a leak) vs heavy workloads; alerts (notification with Nhắc sau / Hẹn restart tối nay / Xem chi tiết actions, orange `memorychip` icon, RAM line + "Chi tiết bộ nhớ…" in the menu) never restart the Mac — a wall-clock reminder posts a checklist computed at fire time. Restart outcomes (pre-shutdown sample vs first post-boot sample in [boot+10min, 2h]) tune thresholds automatically. State in `~/Library/Application Support/MagicApple/memory/` (samples-*.jsonl 14 d, daily.json 180 d, learner.json, state.json). Log category `memory`.
- Charge monitor: `ChargeService` polls SMC VD0R/ID0R/PDTR/PSTR on a utility-queue DispatchSourceTimer — 5 s while on AC, 1 s while the status menu is open, stopped on battery (the other intentional polling timer). AC state and advertised adapter W/V (`Watts`, `AdapterVoltage` keys, mV) refresh on `IOPSNotificationCreateRunLoopSource`, not per tick. `ChargeMonitor` (MagicCore) confirms a problem after 15 s continuous (lowVoltage / underpowered / loadExceedsAdapter), recovers after 10 s healthy, alerts ≤1/60 s. Events → macOS notification (no sound, only in a packaged .app), orange `bolt.trianglebadge.exclamationmark` status icon, orange Touch Bar battery cap (`5V ⚠︎` / `−12W`), and a `Sạc:` line at the top of the menu. Log category `charge`.
- Fan control: `MagicFanHelper` XPC daemon (`dev.magicapple.fanhelper`, launchd on-demand, runs as root) owns SMC writes (F0Md/F0Tg; watchdog → auto after 5 s silence, exits after 60 s idle). Clients are gated by `setConnectionCodeSigningRequirement` (leaf cert SHA-1 baked in `FanXPC.swift`; build-app.sh verifies it matches "MagicApple Local Signing"). The app only reads SMC (no root). Install/uninstall via menu (`Cài helper điều khiển quạt…` → `/usr/bin/osascript` subprocess admin prompt) or scripts/install-fan-helper.sh / uninstall-fan-helper.sh.
- Temperatures widget: a 1 s DispatchSourceTimer (tolerance 0.1 s) is the one intentional polling timer besides the minute clock — runs only while the bar is presented and the screen is awake; sensor reads happen on a utility queue (~6 ms/pass on M2, 33 SMC keys). SMC key discovery: index enumeration is a stub on Apple Silicon (every index returns #KEY), so `Tp*`, `Tg*`, `TB?T` names are probed directly; lists logged once via `temps: cpu=… gpu=… bat=…`.
- Volume gesture stats: one `.notice` line per edge-slide gesture end; with debugGestures, a CSV per gesture is also written to `~/Library/Logs/MagicApple/vol-trace-<ts>.csv` (last 20, ≤3 days) (`vol gesture: frames=… coarse=… fine=… jumps=… keysTimedOut=… catchUpMs=…`).
- `--volume-bench` / `--volume-selftest` — synthetic edge-slide swipes / 4 up+down media-key steps (compares hybrid vs prior keys-only design). Debug builds only (`#if DEBUG`, lives in `Sources/MagicApple/Debug/DevTools.swift`).
- `--no-onboarding` — skips the first-run NSAlert.
- `--refresh-login-item` — re-registers the LaunchAgent (SMAppService) and exits before any app setup; run it from OUTSIDE the agent job (`unregister()` kills the job's children). Launch-at-login mechanism: the BTM/smd-submitted job carries an LWCR bound to the cdhash at registration time — after the bundle is replaced, every login spawn dies SIGKILL/EX_CONFIG until re-registered. `agentRegisteredStamp` (prefs suite) records `CFBundleVersion-<exe mtime>` of the build that registered; ~120 s after launch any instance whose stamp differs self-heals via `launchctl asuser <uid> <exe> --refresh-login-item` (the refresh kills the current agent instance, and the fresh registration's RunAtLoad immediately respawns it). `build-app.sh --install` runs the flag after copying the bundle so the BTM job (the only job — no direct bootstrap) stays spawnable.
- The ✕ close box is suppressed by `bar.escapeKeyReplacementItemIdentifier`
  pointing at a zero-width custom item — the system draws its close glyph in
  that slot and ours replaces it. DFR close-box calls alone did nothing.

- Mouse scroll inversion (`Cuộn chuột` menu → `scrollInvertVertical`/`scrollInvertHorizontal` in config.json): only mouse-originated scrolls are flipped; trackpads and the macOS "Natural scrolling" setting are untouched. Attribution: `CGEventCopyIOHIDEvent`→`IOHIDEventGetSenderID` (dlsym'd, PrivateBridge/ScrollHID.m) → `IORegistryEntryIDMatching` → trackpad iff `HIDScrollAccelerationType == "HIDTrackpadScrollAcceleration"` or a service/parent conforms to `AppleMultitouchTrackpadHIDEventDriver` (cached per sender; misses retried after 5 s). No HID event/sender → events posted by other apps (`.eventSourceUnixProcessID` ≠ 0) pass through; otherwise the `ScrollSourceClassifier` + `mt.trackpadTouched(within: 0.15)` heuristic decides. Continuous events (Magic Mouse — in-place edits don't survive: delivery recomputes FixedPt/PointDelta from the original server-side HID data) are SWALLOWED and reposted via `CGEvent.tapPostEvent` as synthetic `.pixel` events carrying the same phases/location/flags/timestamp with negated Delta/FixedPt/Point deltas (`ScrollRewrite` in MagicCore picks values; reposted events are marked via `.eventSourceUserData` = "MAGIC"). Discrete wheel mice are edited in place (Delta → FixedPt → Point write order). `--scroll-repost-selftest` (debug) treats posted synthetic scrolls as mouse to exercise the repost path.

## Hardware-only verification

Event-tap gesture suppression, pointer hold/replay, hot-plug restart
(Bluetooth trackpad), calibration learning, and Touch Bar ✕/tray taps need
physical input — unit tests cover the engines only. Watch
`log stream --predicate 'subsystem == "dev.magicapple.MagicApple"'` while
touching to see frame rates and whether stationary fingers still emit frames.
