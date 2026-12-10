# MagicApple v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A menu-bar macOS app replacing the user's BetterTouchTool setup (7 trackpad gestures incl. continuous volume + tab scrub, custom Touch Bar, self-calibration) at ≤ ~40 MB idle RSS.

**Architecture:** SwiftPM package with three targets: `PrivateBridge` (Objective-C; dlopen/dlsym wrappers for MultitouchSupport + private NSTouchBar/DFRFoundation API), `MagicCore` (pure Swift, no AppKit: config model, per-device gesture state machine, tab stepper, volume math, calibrator — fully unit-tested with synthetic touch frames), `MagicApple` (executable: AppKit services that feed frames into `MagicCore` and execute actions). A shell script assembles and signs `MagicApple.app`.

**Tech Stack:** Swift 6.3 toolchain, Swift language mode 5 (C callbacks + AppKit without fighting strict concurrency), AppKit, CoreGraphics (CGEvent, event tap), CoreAudio/AudioToolbox, IOKit (power sources, device notifications), ServiceManagement (SMAppService), swift-testing (`import Testing`; XCTest is not available with Command Line Tools). No third-party dependencies. No Xcode.

**Spec:** `docs/superpowers/specs/2026-12-01-magic-apple-design.md` (Vietnamese). Read it first; this plan argues from it.

## Global Constraints

- macOS 27, Apple Silicon (Mac14,7, MacBook Pro 13" M2 with Touch Bar); deployment target macOS 14 in Package.swift is fine.
- Only Command Line Tools are installed (`/Library/Developer/CommandLineTools`); build with `swift build` / `swift test`.
- Private frameworks are loaded at runtime with `dlopen("/System/Library/PrivateFrameworks/<Name>.framework/<Name>")`; never link them. Missing symbols → feature disabled + menu-bar warning, never a crash.
- Bundle id `dev.magicapple.MagicApple`, app name `MagicApple`, `LSUIElement = YES`.
- Config: `~/Library/Application Support/MagicApple/config.json`; calibration: `~/Library/Application Support/MagicApple/calibration.json` (keyed per device).
- Idle: no polling timers except the minute-boundary clock timer; multitouch is callback-driven.
- All thresholds are in physical millimetres derived from each device's sensor surface size.
- Debug logging only when `defaults read dev.magicapple.MagicApple debugGestures` is true (os.Logger, subsystem `dev.magicapple.MagicApple`).
- Do not add or remove comments beyond what is needed; compact idiomatic Swift.

## Review Focus

1. A normal 1-finger cursor move that starts inside the left edge zone and goes horizontally must move the cursor (buffered movement replayed) and must not change volume. → Task 2 test `edgeHorizontalReleasesWithReplay`, Task 5 manual check.
2. The synthetic ⌃ held during tab scrub must always be released: on lift, on device removal, on sleep, on gestures being disabled, on app quit. → Task 3 `TabScrubSession` tests + Task 5 `KeySynth.releaseAllHeld()` wiring.
3. The event tap can be disabled by the system (`tapDisabledByTimeout` / `tapDisabledByUserInput`); it must be re-enabled immediately, else 4-finger clicks leak through as left clicks. → Task 5.
4. Sleep/wake and Bluetooth connect/disconnect of the Magic Trackpad must keep gestures working without relaunch. → Task 4.
5. Two-finger scroll, two-finger tap (right click), and 4-finger swipe (desktop switch, system) must never fire any MagicApple action. → Task 2 tests `twoFingerScrollFiresNothing`, `fourFingerSwipeFiresNothing`.

---

## File Structure

```
Package.swift
Sources/PrivateBridge/include/PrivateBridge.h   MT types + C/ObjC wrapper decls
Sources/PrivateBridge/Multitouch.m              dlopen MultitouchSupport, device list, start/stop, callback registration, geometry
Sources/PrivateBridge/TouchBarPrivate.m         presentSystemModal / minimize / control-strip presence via runtime lookup
Sources/MagicCore/Config.swift                  Trigger, Action, KeyShortcut, Binding, TouchBarWidget, AppConfig(.default)
Sources/MagicCore/Thresholds.swift              Thresholds, ThresholdKey, bounds, step sizes
Sources/MagicCore/TouchFrame.swift              Touch, TouchFrame, DeviceGeometry
Sources/MagicCore/GestureEngine.swift           per-device state machine → [GestureEvent]
Sources/MagicCore/TabScrubSession.swift         deltas + edge dwell → tab steps
Sources/MagicCore/VolumeMath.swift              relative volume mapping
Sources/MagicCore/Calibrator.swift              signals → threshold adjustments
Sources/MagicApple/main.swift, AppDelegate.swift
Sources/MagicApple/StatusMenu.swift
Sources/MagicApple/ConfigStore.swift
Sources/MagicApple/Input/MultitouchService.swift
Sources/MagicApple/Input/EventTapService.swift
Sources/MagicApple/Actions/ActionExecutor.swift
Sources/MagicApple/Actions/KeySynth.swift
Sources/MagicApple/Actions/VolumeController.swift
Sources/MagicApple/Actions/VolumeHUD.swift
Sources/MagicApple/TouchBar/TouchBarController.swift (+ DateTimeItem, BatteryItem, DockItem)
Sources/MagicApple/System/BTTWatcher.swift, Permissions.swift, LaunchAtLogin.swift
Tests/MagicCoreTests/*.swift
Resources/Info.plist
scripts/make-signing-cert.sh, scripts/build-app.sh
AGENTS.md
```

---

### Task 1: Package scaffold + config model

**Files:** Create `Package.swift`, `Sources/MagicCore/{Config,Thresholds,TouchFrame}.swift`, `Tests/MagicCoreTests/ConfigTests.swift`, minimal `Sources/MagicApple/main.swift` (prints nothing, runs NSApplication), empty-but-compiling `PrivateBridge`.

**Interfaces — Produces:**
```swift
public enum Side: String, Codable { case left, right }
public enum Direction: String, Codable { case up, down, left, right }
public enum Edge: String, Codable { case left, right }
public enum Trigger: Codable, Hashable {
  case tap(fingers: Int), click(fingers: Int), tipTap(side: Side),
       swipe(fingers: Int, direction: Direction), edgeSlide(edge: Edge, fingers: Int),
       horizontalDrag(fingers: Int)
}
public enum Modifier: String, Codable { case command, option, control, shift }
public struct KeyShortcut: Codable, Hashable { public var keyCode: UInt16; public var modifiers: Set<Modifier> }
public enum Action: Codable, Hashable { case middleClick, keyShortcut(KeyShortcut), openApp(bundleID: String), volumeSlider, tabScrub }
public struct Binding: Codable, Hashable { public var trigger: Trigger; public var actions: [Action]; public var enabled: Bool }
public enum TouchBarWidget: Codable, Hashable { case dateTime(format: String), batteryRemaining, dock }
public struct AppConfig: Codable, Equatable { public var version: Int; public var bindings: [Binding]; public var touchBar: [TouchBarWidget]; public var calibrationEnabled: Bool; public static let `default`: AppConfig }
public struct Touch: Equatable { public var id: Int32; public var x: Double; public var y: Double }   // normalized 0...1, y=0 bottom
public struct TouchFrame: Equatable { public var timestamp: Double; public var touches: [Touch] }   // only contacts in touching state
public struct DeviceGeometry: Codable, Equatable { public var widthMM: Double; public var heightMM: Double }
public enum ThresholdKey: String, Codable, CaseIterable { case tapMaxDuration, tapMaxMovementMM, edgeZoneMM, directionLockMM, swipeMinMM, tipTapRestMaxMoveMM, tabStepMM }
public struct Thresholds: Codable, Equatable { subscript(key: ThresholdKey) -> Double { get set }; static let `default`; static func bounds(_:) -> ClosedRange<Double>; static func step(_:) -> Double; mutating func adjust(_ key: ThresholdKey, by steps: Int) }   // clamps
```
Default thresholds / bounds / step (exact):

| key | default | bounds | step |
|---|---|---|---|
| tapMaxDuration (s) | 0.20 | 0.12…0.30 | 0.01 |
| tapMaxMovementMM | 2.5 | 1.5…4.0 | 0.25 |
| edgeZoneMM | 10 | 6…16 | 0.5 |
| directionLockMM | 4 | 2.5…6 | 0.25 |
| swipeMinMM | 12 | 8…20 | 1 |
| tipTapRestMaxMoveMM | 1.5 | 0.8…3.0 | 0.1 |
| tabStepMM | 10 | 6…16 | 0.5 |

`AppConfig.default` bindings, in this order, all enabled: `tap(3)→[middleClick]`, `click(4)→[keyShortcut(13 /*W*/, [command])]`, `tipTap(left)→[keyShortcut(123, [option, command])]`, `tipTap(right)→[keyShortcut(124, [option, command])]`, `edgeSlide(left,1)→[volumeSlider]`, `swipe(3, down)→[openApp("com.apple.finder")]`, `horizontalDrag(3)→[tabScrub]`. touchBar: `[dateTime("EEE dd/MM h:mm a"), batteryRemaining, dock]`. `calibrationEnabled = true`, `version = 1`.

- [ ] Step 1: Write `ConfigTests`: `defaultHasSevenBindingsInOrder` (asserts the exact list above), `configRoundTripsThroughJSON` (encode→decode equals), `thresholdAdjustClamps` (adjust tapMaxDuration by +100 → 0.30; by −100 → 0.12; tabStepMM by +1 → 10.5).
- [ ] Step 2: `swift test` → fails (types missing).
- [ ] Step 3: Implement the types. Package.swift: `swiftLanguageModes: [.v5]`, platforms `.macOS(.v14)`, targets `PrivateBridge` (ObjC, linkerSettings `.linkedFramework("AppKit")`), `MagicCore`, `MagicApple` (depends on both), test target `MagicCoreTests`.
- [ ] Step 4: `swift test` → all pass; `swift build` succeeds.
- [ ] Step 5: Commit `feat: scaffold package and config model`.

### Task 2: GestureEngine (per-device state machine)

**Files:** Create `Sources/MagicCore/GestureEngine.swift`, `Tests/MagicCoreTests/GestureEngineTests.swift` (+ a small frame-builder helper in tests, e.g. `FrameScript` producing frames at 8 ms intervals with linear finger paths).

**Interfaces — Consumes:** Task 1 types. **Produces:**
```swift
public struct ContinuousSample: Equatable { public var deltaMM: SIMD2<Double>; public var minX: Double; public var maxX: Double; public var timestamp: Double }  // delta since previous sample; min/max normalized x of current touches
public enum GestureEvent: Equatable {
  case discrete(Trigger)
  case continuousBegan(Trigger)
  case continuousChanged(Trigger, ContinuousSample)
  case continuousEnded(Trigger)
  case holdPointer
  case releasePointer(replay: Bool)
  case nearMiss(Trigger, ThresholdKey)
}
public final class GestureEngine {
  public init(geometry: DeviceGeometry, thresholds: Thresholds, enabled: Set<Trigger>)
  public var thresholds: Thresholds; public var enabled: Set<Trigger>
  public private(set) var touchCount: Int
  public func process(_ frame: TouchFrame) -> [GestureEvent]
  public func consumeClick() -> Trigger?   // .click(fingers: touchCount) if enabled; marks session as clicked
  public func reset() -> [GestureEvent]    // ends any continuous gesture / releases pointer (device removed, sleep, disable)
}
```
**Recognition rules** (a *session* = first touch down → all touches up; down/up inferred by diffing touch ids between frames; mm = normalized × geometry):
- **tap(3):** session max count = 3, the 3 downs within 0.08 s, last-up − first-down ≤ tapMaxDuration, each touch's max displacement ≤ tapMaxMovementMM, not clicked, no gesture locked → `discrete(.tap(3))` on last up. If it fails only by duration ≤ 1.5× or movement ≤ 1.5× the threshold → `nearMiss(.tap(3), key)`.
- **tipTap:** touch A down and its displacement ≤ tipTapRestMaxMoveMM, A held ≥ 0.10 s before B goes down, count never > 2; B up within tapMaxDuration with displacement ≤ tapMaxMovementMM → `discrete(.tipTap(B.x < A.x ? .left : .right))`. Repeatable while A stays down. Near-miss on B duration/movement within 1.5× → `nearMiss(.tipTap(side), key)`.
- **3-finger lock:** once count = 3 (and not tap-eligible any more), centroid displacement since the 3rd down ≥ directionLockMM locks the axis by the dominant component. Vertical down: when |dy| ≥ swipeMinMM → `discrete(.swipe(3, .down))` once per session; near-miss if session ends with 0.6×swipeMinMM ≤ |dy| < swipeMinMM → `nearMiss(.swipe(3,.down), .swipeMinMM)`. Vertical up: ignored (Mission Control). Horizontal: `continuousBegan(.horizontalDrag(3))`, then `continuousChanged` every frame while count ≥ 3; when count drops below 3 → `continuousEnded`.
- **edgeSlide(left,1):** first touch of session lands with x·widthMM ≤ edgeZoneMM → `holdPointer` immediately. Then: displacement ≥ directionLockMM with |dy| > |dx| → claimed: `continuousBegan(.edgeSlide(.left,1))`, `continuousChanged` per frame, on lift `continuousEnded` + `releasePointer(replay: false)`. Otherwise (horizontal-dominant lock, a 2nd touch down, lift before lock, or 0.30 s elapsed without lock) → `releasePointer(replay: true)` and the session proceeds as normal (still eligible for tipTap if a 2nd touch came down).
- **click:** `consumeClick()` returns `.click(4)` only when touchCount == 4 and enabled; a clicked session emits nothing else.
- Any trigger not in `enabled` is never emitted (holdPointer/releasePointer only when edgeSlide enabled).

- [ ] Step 1: Write tests (geometry 160×115 mm unless stated, default thresholds, all default triggers enabled):
  - `threeFingerTapFires` → events contain exactly `[.discrete(.tap(fingers: 3))]`.
  - `threeFingerSlowTapIsNearMiss` (duration 0.25 s) → `[.nearMiss(.tap(fingers:3), .tapMaxDuration)]`, no discrete.
  - `tipTapLeftAndRight` → B left of A → `.tipTap(.left)`; then within same session B right of A → `.tipTap(.right)`.
  - `twoFingerSimultaneousTapIsNotTipTap` (both down within 0.02 s) → no events.
  - `threeFingerSwipeDownFiresOnce` (move 30 mm down) → exactly one `.discrete(.swipe(fingers:3, direction:.down))`.
  - `threeFingerSwipeUpIgnored` → no events.
  - `threeFingerHorizontalDragStreams` (move 40 mm right) → `continuousBegan(.horizontalDrag(3))`, ≥1 `continuousChanged` whose summed deltaMM.x ≈ 40 − lock distance (±1), then `continuousEnded`.
  - `edgeVerticalClaims` (start x = 5 mm, move 30 mm up) → first event `.holdPointer`, then `continuousBegan(.edgeSlide(edge:.left, fingers:1))`, changes summing dy ≈ +30 (±directionLock), end with `continuousEnded` then `.releasePointer(replay:false)`.
  - `edgeHorizontalReleasesWithReplay` (start x = 5 mm, move 20 mm right) → `.holdPointer` then `.releasePointer(replay:true)`, no edgeSlide events.
  - `edgeRestTimeoutReleases` (rest 0.4 s) → `.releasePointer(replay:true)` emitted at ≥0.30 s.
  - `outsideEdgeNoHold` (start x = 40 mm) → no `.holdPointer`.
  - `fourFingerClickConsumed`: 4 touches down, `consumeClick()` == `.click(fingers:4)`; after lift, no tap/swipe events; with 3 touches `consumeClick()` == nil.
  - `twoFingerScrollFiresNothing` (2 fingers move 30 mm down), `fourFingerSwipeFiresNothing` (4 fingers move 40 mm left) → no events.
  - `disabledTriggerNeverEmitted` (enabled = all except tap(3); 3-finger tap) → no events.
  - `resetEndsContinuous`: mid horizontal drag, `reset()` returns `[.continuousEnded(.horizontalDrag(fingers:3))]`; mid edge hold, returns `[.releasePointer(replay:true)]`.
- [ ] Step 2: `swift test --filter GestureEngineTests` → fail.
- [ ] Step 3: Implement `GestureEngine`. Avoid per-frame heap growth (keep per-touch state in a small dictionary keyed by id, cleared per session).
- [ ] Step 4: `swift test` → pass.
- [ ] Step 5: Commit `feat: gesture engine`.

### Task 3: TabScrubSession, VolumeMath, Calibrator

**Files:** Create `Sources/MagicCore/{TabScrubSession,VolumeMath,Calibrator}.swift`, tests `TabScrubTests.swift`, `VolumeMathTests.swift`, `CalibratorTests.swift`.

**Interfaces — Produces:**
```swift
public struct TabScrubSession {
  public init(geometry: DeviceGeometry, stepMM: Double)
  public mutating func feed(_ s: ContinuousSample) -> Int   // signed tab steps to emit now (+ = right)
  public private(set) var netSteps: Int
}
public enum VolumeMath { public static func apply(current: Double, deltaYMM: Double, heightMM: Double, sensitivity: Double = 1.0) -> Double }  // clamp 0...1; full height × sensitivity = 1.0
public enum CalibrationSignal: Equatable { case fired(Trigger, at: Double), nearMiss(Trigger, ThresholdKey, at: Double), scrubEnded(netSteps: Int, at: Double) }
public struct Calibrator { public init(thresholds: Thresholds); public private(set) var thresholds: Thresholds; public mutating func record(_ s: CalibrationSignal) -> Bool /* true if thresholds changed */ }
```
- TabScrub: accumulate deltaMM.x; each full `stepMM` in one direction → ±1 (residual kept; reversing direction subtracts). Edge auto-repeat: if moving right and `maxX ≥ 1 − 8/widthMM` (left: `minX ≤ 8/widthMM`) and |deltaMM.x| summed over the last 0.15 s < 1 mm, after 0.35 s of dwell emit one step in the last direction every 0.18 s (timestamp-driven, no timers). Moving back inward >2 mm stops repeat.
- Calibrator rules (window 1.5 s): `fired(.tipTap(x))` followed by `fired(.tipTap(opposite))` → tighten: `tapMaxDuration −1 step`, `tipTapRestMaxMoveMM −1 step`. `scrubEnded(netSteps: ±1)` followed within the window by `scrubEnded` with opposite sign → `tabStepMM +1 step`. `nearMiss(t, key)` followed by `fired(t)` (same trigger) → loosen `key` one step (`+1` for all keys except none; every key loosens by increasing). Each signal pair consumed once.

- [ ] Step 1: Tests: `stepsEvery10mm` (feed 35 mm right in 1 mm samples → total 3), `reverseSubtracts` (25 right then 15 left → net 1), `edgeDwellAutoRepeats` (maxX at edge, stationary 0.35+0.18×3 s → ≥3 extra steps, rate within ±1), `inwardStopsRepeat`; `volumeRelative` (0.5 + 57.5 mm of 115 → 1.0; 0.5 − 28.75 → 0.25; clamps at 0 and 1); `tipTapReversalTightens`, `scrubReversalWidensStep`, `nearMissThenFireLoosens` (tapMaxDuration 0.20 → 0.21), `unrelatedSignalsNoChange`, `outsideWindowNoChange` (1.6 s apart).
- [ ] Step 2: run → fail. Step 3: implement. Step 4: `swift test` → pass. Step 5: commit `feat: tab scrub, volume math, calibrator`.

### Task 4: PrivateBridge + MultitouchService (real devices)

**Files:** `Sources/PrivateBridge/include/PrivateBridge.h`, `Sources/PrivateBridge/Multitouch.m`, `Sources/MagicApple/Input/MultitouchService.swift`.

**Interfaces — Produces:**
```c
// MT touch layout (64-bit, widely used): frame:int32, timestamp:double, identifier:int32, state:int32, fingerID:int32, handID:int32,
// normalized{pos{x,y:float}, vel{x,y:float}}, size:float, zero1:int32, angle, majorAxis, minorAxis:float,
// absolute{pos,vel}, zero2[2]:int32, density:float.  Touching states: 3 (make touch) and 4 (touching).
typedef void (*PBFrameHandler)(void *device, const PBTouch *touches, int count, double timestamp, void *ctx);
bool PBMultitouchAvailable(void);
CFArrayRef PBCopyDevices(void);                       // MTDeviceCreateList
bool PBDeviceIsBuiltIn(void *device);
bool PBDeviceGetSizeMM(void *device, double *w, double *h);   // MTDeviceGetSensorSurfaceDimensions (1/100 mm)
uint64_t PBDeviceGetID(void *device); int32_t PBDeviceGetFamilyID(void *device);
void PBDeviceStart(void *device, PBFrameHandler handler, void *ctx); void PBDeviceStop(void *device);
```
(`PBTouch` = simplified {id, state, x, y}; the .m converts from the raw MT struct inside the registered C callback, keeping a device→(handler,ctx) table.)
```swift
final class MultitouchService {
  init(config: () -> AppConfig, thresholds: (String) -> Thresholds, onEvents: @escaping (_ deviceKey: String, _ geometry: DeviceGeometry, [GestureEvent]) -> Void)
  func start(); func stop(); func restart()        // restart = stop + re-enumerate (wake / hot-plug)
  func consumeClick() -> Trigger?                  // thread-safe; asks each engine
  func resetAll() -> [(String, [GestureEvent])]    // for disable/sleep
  var deviceSummaries: [String]                    // for menu/debug: "Built-in 157×97mm" etc.
}
```
- Device key: `"builtin"` for built-in, else `"ext-\(PBDeviceGetID)"`. Trackpad filter: built-in, or external with widthMM > heightMM (Magic Mouse surface is taller than wide → skip). Log family IDs in debug mode.
- Engines are mutated only on the MT callback thread guarded by an `os_unfair_lock` (shared with `consumeClick` called from the event-tap thread). Events are delivered on the main queue.
- Hot-plug: `IOServiceAddMatchingNotification` for `"AppleMultitouchDevice"` (first-match + terminated) → debounce 0.5 s → `restart()`. Wake: `NSWorkspace.didWakeNotification` → `restart()`; `willSleepNotification` → `resetAll()` delivered.

- [ ] Step 1: Implement bridge + service; wire into a temporary debug path in `AppDelegate` that logs device summaries and events when `debugGestures` is on.
- [ ] Step 2: Verify: `swift build`; run `.build/debug/MagicApple` with `defaults write dev.magicapple.MagicApple debugGestures -bool YES`; `log stream --predicate 'subsystem == "dev.magicapple.MagicApple"'` shows the built-in trackpad with plausible size (≈ 130–165 mm × 80–100 mm) and the Magic Trackpad if connected. Physical gesture checks are done by the user at the end (agents can't touch the trackpad).
- [ ] Step 3: Commit `feat: multitouch bridge and device service`.

### Task 5: Event tap + actions + volume HUD

**Files:** `Input/EventTapService.swift`, `Actions/{ActionExecutor,KeySynth,VolumeController,VolumeHUD}.swift`.

**Interfaces — Produces:**
```swift
final class EventTapService { init(consumeClick: @escaping () -> Trigger?, onClickTrigger: @escaping (Trigger) -> Void); func start() -> Bool; func stop(); var enabled: Bool; var pointerDelta: (dx: Double, dy: Double) /* accumulated while held */ }
enum KeySynth { static func press(_ s: KeyShortcut); static func holdModifier(_ m: Modifier); static func releaseAllHeld(); static func middleClick() }
final class VolumeController { var volume: Double? /* nil = unsupported */; func set(_ v: Double); var isMuted: Bool; func unmute() }   // default output device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume
final class VolumeHUD { func show(level: Double?) ; func scheduleHide(after: TimeInterval = 1.0) }
final class ActionExecutor { init(config: () -> AppConfig, volume: VolumeController, hud: VolumeHUD); func handle(deviceKey: String, geometry: DeviceGeometry, events: [GestureEvent]); func cancelAll() }
```
- Tap: `.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`, mask leftMouseDown/leftMouseUp/mouseMoved/leftMouseDragged. On leftMouseDown: if `consumeClick()` returns a trigger → swallow down and the matching up, fire. On `tapDisabledByTimeout`/`ByUserInput` → `CGEvent.tapEnable(tap, true)`. When `enabled == false` everything passes. mouseMoved deltas accumulated into `pointerDelta` while pointer is held.
- `holdPointer` → `CGAssociateMouseAndMouseCursorPosition(0)`, reset delta; `releasePointer(replay:true)` → re-associate, then `CGWarpMouseCursorPosition(current + delta)` (clamped to the union of screen frames) and post one mouseMoved; `replay:false` → just re-associate.
- Arrow keys (123–126) posted with `.maskSecondaryFn` + `.maskNumericPad` in addition to modifiers. Middle click = `otherMouseDown/Up` button 2 at current location.
- tabScrub: on began → `holdModifier(.control)`; each step → Tab (keyCode 48) with control flag (and shift for negative); on ended/cancel → `releaseAllHeld()`. `releaseAllHeld()` is also called from `cancelAll()`, gesture disable, sleep, and `applicationWillTerminate`.
- volumeSlider: on began → if muted unmute; `VolumeMath.apply` per change; HUD shows level live (or "unsupported" when `volume == nil`); on end `scheduleHide`.
- openApp: `NSWorkspace.shared.openApplication(at:configuration:)` with `activates = true` (Finder reopen opens a window if none).
- HUD: borderless non-activating `NSPanel`, `.statusBar` level, ignores mouse, ~200×36 pt rounded with speaker symbol + bar, bottom-centre of the screen containing the cursor, fades out 0.2 s. Created lazily, kept for reuse.
- Calibration signals: executor forwards `.discrete` as `fired`, `.nearMiss`, and tab scrub `scrubEnded(netSteps:)` to the app's calibrator (closure `onCalibrationSignal(deviceKey, CalibrationSignal)`).

- [ ] Step 1: Implement. Step 2: `swift build`; run app; verify `EventTapService.start()` returns true when Accessibility is trusted and logs a warning (no crash) when not; the HUD can be shown via debug launch flag `--show-volume-hud` (renders level 0.5 for 2 s; capture with `screencapture -x /tmp/hud.png`). Step 3: commit `feat: event tap and actions`.

### Task 6: Touch Bar

**Files:** `Sources/PrivateBridge/TouchBarPrivate.m` (+ header decls), `Sources/MagicApple/TouchBar/*.swift`.

**Interfaces — Produces:**
```c
bool PBTouchBarAvailable(void);
void PBPresentSystemModal(NSTouchBar *bar, NSString *trayIdentifier);   // presentSystemModalTouchBar:placement:1 systemTrayItemIdentifier: (fallback to older selector)
void PBMinimizeSystemModal(NSTouchBar *bar); void PBDismissSystemModal(NSTouchBar *bar);
void PBAddSystemTrayItem(NSTouchBarItem *item); void PBSetControlStripPresence(NSString *identifier, bool present);  // DFRElementSetControlStripPresenceForIdentifier
void PBShowsCloseBoxWhenFrontmost(bool show);                           // DFRSystemModalShowsCloseBoxWhenFrontMost
```
```swift
final class TouchBarController: NSObject, NSTouchBarDelegate { init(widgets: [TouchBarWidget]); func present(); func refreshAfterWake() }
```
- Close box via `PBShowsCloseBoxWhenFrontmost(true)`; ✕ minimizes to Control Strip; a tray item (app icon button) in Control Strip re-presents; menu bar "Show Touch Bar" re-presents. Dismissed state is session-only.
- DateTime: `DateFormatter` locale `en_US_POSIX`, format from config; timer fires at the next minute boundary then every 60 s (tolerance 1 s); refresh on wake and on `NSSystemClockDidChange`.
- Battery: `IOPSNotificationCreateRunLoopSource`; `IOPSGetTimeRemainingEstimate()` → `kIOPSTimeRemainingUnlimited` → `∞`, `kIOPSTimeRemainingUnknown` → `…`, else `h:mm`.
- Dock: horizontal `NSScrollView` + `NSStackView` of 30 pt icon buttons with a 3 pt dot below, for `NSWorkspace.shared.runningApplications` with `.regular` policy in launch order; tap → `activate()`. Updates on `didLaunch/didTerminate` notifications. Icons resized once to 30 pt and cached by bundle id; evict on terminate.

- [ ] Step 1: Implement. Step 2: run app; `screencapture -b /tmp/touchbar.png` shows ✕, date `EEE dd/MM h:mm a`, battery, app icons; keep the PNG for review. Step 3: commit `feat: custom touch bar`.

### Task 7: App shell, persistence, BTT warning, permissions, launch at login

**Files:** `main.swift`, `AppDelegate.swift`, `StatusMenu.swift`, `ConfigStore.swift`, `System/{BTTWatcher,Permissions,LaunchAtLogin}.swift`.

**Interfaces — Produces:**
```swift
final class ConfigStore { static let shared; private(set) var config: AppConfig; func thresholds(for deviceKey: String) -> Thresholds; func setThresholds(_ t: Thresholds, for deviceKey: String); func resetCalibration() }  // writes default config on first run; corrupted JSON → back up as config.json.bak and use default; calibration saves debounced 2 s
```
- Menu (`NSStatusItem`, SF Symbol `hand.tap`): status line (warnings: "BetterTouchTool đang chạy — hãy thoát nó", "Cần quyền Accessibility", "Không tải được MultitouchSupport"), "Bật cử chỉ" (toggle; off → `resetAll` + `cancelAll` + tap pass-through), "Hiện Touch Bar", "Tự hiệu chỉnh" (toggle → saved to config), "Reset calibration", "Mở khi đăng nhập" (SMAppService.mainApp), "Mở thư mục cấu hình", "Thoát".
- Permissions: `AXIsProcessTrustedWithOptions(prompt: true)` on first launch; poll `AXIsProcessTrusted()` every 2 s **only while untrusted**, then start the event tap and stop polling.
- BTTWatcher: bundle id `com.hegenberg.BetterTouchTool`; check at launch + `didLaunch/didTerminate` notifications.
- First run (no config file): show one `NSAlert` explaining: grant Accessibility; set *Trackpad → More Gestures → Swipe between full-screen applications → Four Fingers*; quit BetterTouchTool.
- Calibrator per device fed by executor; thresholds pushed back into the engine of that device.

- [ ] Step 1: Implement. Step 2: run; menu appears; toggling works; delete config dir in a temp HOME (`HOME=/tmp/mahome .build/debug/MagicApple`) creates `config.json` equal to `AppConfig.default`. Step 3: commit `feat: app shell`.

### Task 8: Packaging, signing, install, measurement

**Files:** `Resources/Info.plist`, `scripts/make-signing-cert.sh`, `scripts/build-app.sh`, `AGENTS.md`.
- `make-signing-cert.sh`: create a self-signed code-signing identity "MagicApple Local Signing" (openssl, EKU codeSigning) in the login keychain and trust it for code signing (may prompt the user once). Idempotent.
- `build-app.sh`: `swift build -c release`, assemble `build/MagicApple.app` (Info.plist: `CFBundleIdentifier dev.magicapple.MagicApple`, `LSUIElement YES`, `LSMinimumSystemVersion 14.0`, version 1.0.0), `codesign --force --options runtime --sign "MagicApple Local Signing"` (fallback ad-hoc `-` with a loud warning), optional `--install` copies to `/Applications` and relaunches.
- AGENTS.md: build/test/run/install commands, debug logging flag, the private-API caveat.
- [ ] Step 1: Implement; `scripts/build-app.sh` succeeds; `codesign -dv build/MagicApple.app` shows the identity.
- [ ] Step 2: Launch installed app; after 60 s idle measure `ps -o rss,%cpu -p <pid>` three times 10 s apart; record numbers vs BetterTouchTool (157 MB). Target ≤ 40 MB, ~0% CPU.
- [ ] Step 3: `swift test` full pass. Commit `chore: packaging and docs`.
