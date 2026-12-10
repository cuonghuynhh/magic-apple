# MagicApple

A lightweight macOS menu-bar app that replaces a personal BetterTouchTool
setup: trackpad gestures, a custom Touch Bar, fan control and AirPods
listening-mode switching. Written in Swift with no third-party dependencies,
it idles at well under 1% CPU and about 25 MB of RAM.

> **Status:** built for personal use on an Apple Silicon MacBook Pro with a
> Touch Bar. It relies on private Apple frameworks, loaded at runtime. If a
> macOS update removes a symbol, that feature turns itself off instead of
> crashing the app.

## Features

**Trackpad gestures** (built-in and Magic Trackpad, with self-calibrating thresholds)

| Gesture | Action |
|---|---|
| Three-finger tap | Middle click |
| Four-finger click | ⌘W |
| TipTap left / right | ⌥⌘← / ⌥⌘→ |
| One-finger slide on the left edge | Volume |
| Three-finger swipe down | Open Finder |
| Three-finger horizontal drag | Scrub through tabs (⌃Tab), auto-repeats at the edge |

**Touch Bar**
- Date and time, MacBook battery time remaining (`∞` while charging).
- Running apps with their icons and activity dots.
- CPU, GPU and battery temperatures. The number's color shows how hot each
  one is, and a single glow under the group grows with the heat and rises
  or settles with the trend. The glow holds still when Reduce Motion is on.
- AirPods slot: tap to cycle the listening mode. It uses Apple's own mode
  icons for each device.
- The system ✕ close button is hidden.

**Fan control**: Apple automatic, Quiet, Balanced and Cool modes. A small
privileged XPC helper does the fan writes and falls back to automatic
control if the app goes quiet.

**AirPods listening modes**: Off, Noise Cancellation, Transparency and
Adaptive, through Core Audio. You can change modes with configurable global
shortcuts (one to cycle, one per mode), from the Touch Bar or from the menu.
Changes made by squeezing the stem or in Control Center show up instantly.

**Reliability**: the app runs as a launchd agent, so macOS relaunches it
after a crash, while a normal Quit stays quit.

## Requirements

- macOS 14 or later, Apple Silicon (tested on an M2 MacBook Pro with a Touch Bar).
- Swift 6 toolchain (Command Line Tools are enough; Xcode is not required).
- Permissions: Accessibility (gestures and synthesized keys) and Bluetooth (AirPods).

## Build and install

```sh
scripts/make-signing-cert.sh       # one-time: self-signed "MagicApple Local Signing" cert
scripts/build-app.sh               # release build → build/MagicApple.app (codesigned)
scripts/build-app.sh --install     # also install to /Applications and launch
```

Development:

```sh
swift build
swift test
.build/debug/MagicApple
```

Fan control needs its helper installed once, from the menu
(*Cài helper điều khiển quạt…*) or with `scripts/install-fan-helper.sh`.
The helper only accepts clients signed with your local signing certificate.
Before building for your own machine, update the certificate hash baked into
`Sources/MagicApple/System/FanXPC.swift` (`build-app.sh` checks that it matches).

## Configuration

- Gesture bindings and Touch Bar layout: `~/Library/Application Support/MagicApple/config.json`
- AirPods mode-icon overrides, per product ID:
  `~/Library/Application Support/MagicApple/listening-mode-icons.json`
  (same format as `Resources/listening-mode-icons.json`)
- Debug logging: `defaults write dev.magicapple.MagicApple.prefs debugGestures -bool YES`,
  then `log stream --predicate 'subsystem == "dev.magicapple.MagicApple"'`

See [AGENTS.md](AGENTS.md) for architecture notes, debug flags and build caveats.

## Layout

```
Sources/PrivateBridge   Objective-C wrappers around private frameworks (dlopen/dlsym)
Sources/MagicCore       Platform-independent engines: gestures, config, thermal levels
Sources/MagicApple      The app: services, Touch Bar, menu, input
Sources/MagicFanHelper  Privileged XPC daemon for SMC fan writes
Tests/MagicCoreTests    Unit tests
```

The menu UI is in Vietnamese.

## License

[MIT](LICENSE)
