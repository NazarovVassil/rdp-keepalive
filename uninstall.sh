#!/bin/bash
# Stop the rdp-keepalive service and remove what ./install.sh created, in
# either layout (per-user or --system).
set -euo pipefail

LABEL="com.local.rdp-keepalive"
UID_NOW="$(id -u)"

USER_PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
USER_SUPPORT="$HOME/Library/Application Support/rdp-keepalive"
SYS_PLIST="/Library/LaunchAgents/$LABEL.plist"
SYS_BIN="/usr/local/bin/rdp-keepalive"

launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true

# Nothing should outlive the job; a stray process would keep clicking.
pkill -x rdp-keepalive 2>/dev/null || true
sleep 1
pkill -9 -x rdp-keepalive 2>/dev/null || true

if [ -f "$SYS_PLIST" ] || [ -f "$SYS_BIN" ]; then
    sudo launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true

# Nothing should outlive the job; a stray process would keep clicking.
pkill -x rdp-keepalive 2>/dev/null || true
sleep 1
pkill -9 -x rdp-keepalive 2>/dev/null || true
    sudo rm -f "$SYS_PLIST" "$SYS_BIN"
    echo "removed system-wide layout"
fi

rm -f "$USER_PLIST"
rm -rf "$USER_SUPPORT"

echo "stopped and removed $LABEL"
