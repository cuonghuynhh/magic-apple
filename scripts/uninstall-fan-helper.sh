#!/bin/sh
# Removes the fan helper and its launchd plist. Requires root.
set -eu
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
run() { if [ $DRY = 1 ]; then echo "+ $*"; else "$@"; fi; }
# best effort: leave the fan in auto before tearing down
run launchctl bootout system/dev.magicapple.fanhelper 2>/dev/null || true
run rm -f /Library/PrivilegedHelperTools/dev.magicapple.fanhelper
run rm -f /Library/LaunchDaemons/dev.magicapple.fanhelper.plist
run rm -f "/Library/Application Support/MagicApple/fanhelper-allowed-cdhashes"
echo "fan helper removed"
