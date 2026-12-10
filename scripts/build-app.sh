#!/bin/sh
# Builds build/MagicApple.app (release, signed). --install copies to
# /Applications and launches it.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ -x "$HOME/fake-clt/usr/bin/swift" ]; then
    SWIFT="$HOME/fake-clt/usr/bin/swift"
else
    SWIFT=swift
fi

"$SWIFT" build -c release

APP="$ROOT/build/MagicApple.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchServices" "$APP/Contents/Library/LaunchAgents" "$APP/Contents/Resources"
cp "$ROOT/.build/release/MagicApple" "$APP/Contents/MacOS/MagicApple"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/.build/release/MagicFanHelper" "$APP/Contents/Library/LaunchServices/dev.magicapple.fanhelper"
cp "$ROOT/Resources/dev.magicapple.fanhelper.plist" "$APP/Contents/Resources/dev.magicapple.fanhelper.plist"
cp "$ROOT/Resources/listening-mode-icons.json" "$APP/Contents/Resources/listening-mode-icons.json"
cp "$ROOT/Resources/dev.magicapple.MagicApple.agent.plist" "$APP/Contents/Library/LaunchAgents/dev.magicapple.MagicApple.agent.plist"
cp "$ROOT/scripts/install-fan-helper.sh" "$APP/Contents/Resources/fan-install.sh"
cp "$ROOT/scripts/uninstall-fan-helper.sh" "$APP/Contents/Resources/fan-uninstall.sh"

IDENTITY="MagicApple Local Signing"
HELPER="$APP/Contents/Library/LaunchServices/dev.magicapple.fanhelper"
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    security find-certificate -c "$IDENTITY" -p > "$APP/Contents/Resources/magicapple-signing.cer"
    codesign --force --options runtime --sign "$IDENTITY" \
        --identifier dev.magicapple.fanhelper "$HELPER"
    codesign --force --options runtime --sign "$IDENTITY" "$APP"
    echo "signed with '$IDENTITY'"
    LEAF="$(security find-certificate -c "$IDENTITY" -Z | awk '/SHA-1 hash/{print $3}')"
    EXP="83FA094F93681DCF37FADEA4C18E8963DE541624"
    if [ "$LEAF" != "$EXP" ]; then
        echo "WARNING: app leaf cert SHA-1 $LEAF != helper requirement $EXP" >&2
        echo "         update fanClientRequirement in Sources/MagicCore/FanXPC.swift" >&2
    fi
else
    echo "WARNING: '$IDENTITY' not found/trusted — signing AD-HOC." >&2
    echo "         Run scripts/make-signing-cert.sh (and its printed trust" >&2
    echo "         command) for a stable local identity." >&2
    codesign --force --sign - "$APP"
fi
codesign -dv "$APP" 2>&1 | grep -E "Signature|Identifier" || true

if [ "${1:-}" = "--install" ]; then
    pkill -x MagicApple 2>/dev/null || true
    # Remove the stale smd-submitted job BEFORE replacing the bundle —
    # its LWCR binds the old binary and every spawn fails EX_CONFIG
    # until re-registered. The BTM registration itself survives; the
    # new app re-registers (LaunchAtLogin.refresh) on launch.
    launchctl bootout "gui/$(id -u)/dev.magicapple.MagicApple.agent" 2>/dev/null || true
    sleep 0.5
    rm -rf /Applications/MagicApple.app
    cp -R "$APP" /Applications/MagicApple.app
    # The smd-submitted job's LWCR binds the previous binary's cdhash —
    # respawns fail (Launch Constraint Violation → EX_CONFIG) until BTM
    # recomputes it (~60 s) and no re-register can hurry that. Load the
    # agent plist directly instead: a bootstrapped job carries no launch
    # constraint, so the app runs under KeepAlive immediately. BTM keeps
    # owning login-time submission; the in-app refresh retries cover
    # non-script updates. Only when the user's intent is ON (persisted
    # in the .prefs suite) so launch-at-login OFF stays OFF.
    if [ "$(defaults read dev.magicapple.MagicApple.prefs launchAtLogin 2>/dev/null || echo 0)" = "1" ]; then
        launchctl bootstrap "gui/$(id -u)" /Applications/MagicApple.app/Contents/Library/LaunchAgents/dev.magicapple.MagicApple.agent.plist 2>/dev/null || true
    fi
    open /Applications/MagicApple.app
    echo "installed and launched /Applications/MagicApple.app"
fi
