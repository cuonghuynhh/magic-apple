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

Run the app: `.build/debug/MagicApple`
Debug gesture logging: `defaults write dev.magicapple.MagicApple debugGestures -bool YES`

Private frameworks (MultitouchSupport, DFRFoundation) are loaded at runtime
via `dlopen` in `Sources/PrivateBridge`; they are never linked. Missing
symbols must disable the feature, never crash.
