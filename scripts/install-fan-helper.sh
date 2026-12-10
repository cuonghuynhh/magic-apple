#!/bin/sh
# Installs dev.magicapple.fanhelper into /Library/PrivilegedHelperTools and
# bootstraps its launchd plist. Requires root (run via sudo / admin prompt).
# --dry-run prints the commands instead.
set -eu
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
APP="${MAGICAPPLE_APP:-/Applications/MagicApple.app}"
SRC="$APP/Contents/Library/LaunchServices/dev.magicapple.fanhelper"
PLIST_SRC="$APP/Contents/Resources/dev.magicapple.fanhelper.plist"
DST=/Library/PrivilegedHelperTools/dev.magicapple.fanhelper
PLIST_DST=/Library/LaunchDaemons/dev.magicapple.fanhelper.plist

run() { if [ $DRY = 1 ]; then echo "+ $*"; else "$@"; fi; }

[ "$DRY" = 1 ] || [ -f "$SRC" ] || { echo "helper not found in $APP" >&2; exit 1; }
# The signing cert must be trusted in the System keychain, or libxpc
# treats client signatures as invalid and the helper rejects check-ins.
CERT="$APP/Contents/Resources/magicapple-signing.cer"
if [ -f "$CERT" ]; then
    run security add-trusted-cert -d -r trustRoot -p codeSign \
        -k /Library/Keychains/System.keychain "$CERT" \
        || echo "WARNING: could not (re)trust signing cert; continuing" >&2
fi
run install -o root -g wheel -m 0544 "$SRC" "$DST"
run install -o root -g wheel -m 0644 "$PLIST_SRC" "$PLIST_DST"
# cdhash allowlist for the helper's fallback client check
CDHASH="$(codesign -dvvv "$APP" 2>&1 | sed -n 's/^CDHash=//p' | head -1)"
if [ -n "$CDHASH" ]; then
    run install -d -o root -g wheel -m 0755 "/Library/Application Support/MagicApple"
    if [ $DRY = 1 ]; then
        echo "+ printf %s '$CDHASH' > '/Library/Application Support/MagicApple/fanhelper-allowed-cdhashes'"
    else
        printf '%s\n' "$CDHASH" > "/Library/Application Support/MagicApple/fanhelper-allowed-cdhashes"
        chown root:wheel "/Library/Application Support/MagicApple/fanhelper-allowed-cdhashes"
        chmod 0644 "/Library/Application Support/MagicApple/fanhelper-allowed-cdhashes"
    fi
fi
run launchctl bootout system/dev.magicapple.fanhelper 2>/dev/null || true
run launchctl bootstrap system "$PLIST_DST"
echo "fan helper installed"
