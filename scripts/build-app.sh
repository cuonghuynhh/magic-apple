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
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/.build/release/MagicApple" "$APP/Contents/MacOS/MagicApple"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

IDENTITY="MagicApple Local Signing"
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    codesign --force --options runtime --sign "$IDENTITY" "$APP"
    echo "signed with '$IDENTITY'"
else
    echo "WARNING: '$IDENTITY' not found/trusted — signing AD-HOC." >&2
    echo "         Run scripts/make-signing-cert.sh (and its printed trust" >&2
    echo "         command) for a stable local identity." >&2
    codesign --force --sign - "$APP"
fi
codesign -dv "$APP" 2>&1 | grep -E "Signature|Identifier" || true

if [ "${1:-}" = "--install" ]; then
    pkill -x MagicApple 2>/dev/null || true
    sleep 0.5
    rm -rf /Applications/MagicApple.app
    cp -R "$APP" /Applications/MagicApple.app
    open /Applications/MagicApple.app
    echo "installed and launched /Applications/MagicApple.app"
fi
