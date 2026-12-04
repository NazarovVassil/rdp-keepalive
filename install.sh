#!/bin/bash
# Install rdp-keepalive as a per-user launchd service: it starts at login,
# runs in the background, and launchd restarts it if it ever dies. It keeps
# going until you run ./uninstall.sh.
#
# Two layouts:
#
#   ./install.sh            user install
#                           binary: ~/Library/Application Support/rdp-keepalive/
#                           plist:  ~/Library/LaunchAgents/
#
#   ./install.sh --system   system-wide agent, boot volume (use this when the
#                           home directory is on an external volume, where
#                           launchd can refuse to load the job)
#                           binary: /usr/local/bin/rdp-keepalive
#                           plist:  /Library/LaunchAgents/
#
# Override any setting with environment variables, e.g.:
#
#   INTERVAL_MIN=4m INTERVAL_MAX=9m AT=32,32 ./install.sh --system
#
set -euo pipefail
cd "$(dirname "$0")"

LABEL="com.local.rdp-keepalive"
SOURCE_BIN="$PWD/bin/rdp-keepalive"

SYSTEM=0
NO_PROBE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --system)   SYSTEM=1 ;;
        --user)     SYSTEM=0 ;;
        --no-probe) NO_PROBE=1 ;;
        *) echo "unknown option: $1 (use --system, --user or --no-probe)" >&2; exit 1 ;;
    esac
    shift
done

if [ "$(id -u)" -eq 0 ]; then
    cat >&2 <<'MSG'
install.sh must run as your own user, not with sudo/root.

It needs your user id to reach gui/<uid>, and it asks for sudo itself where
the system-wide layout needs it. Re-run it as yourself.
MSG
    exit 1
fi

if [ ! -x "$SOURCE_BIN" ]; then
    echo "binary missing; run ./build.sh first" >&2
    exit 1
fi

UID_NOW="$(id -u)"
CONSOLE_USER="$(stat -f%Su /dev/console 2>/dev/null || true)"

MODE="${MODE:-pair}"
AT="${AT:-27,38}"
AT_WINDOWED="${AT_WINDOWED:-32,32}"
INTERVAL_MIN="${INTERVAL_MIN:-5m}"
INTERVAL_MAX="${INTERVAL_MAX:-10m}"
GAP="${GAP:-1}"
IDLE="${IDLE:-5s}"

if [ "$SYSTEM" -eq 1 ]; then
    BIN="/usr/local/bin/rdp-keepalive"
    PLIST="/Library/LaunchAgents/$LABEL.plist"
else
    SUPPORT="$HOME/Library/Application Support/rdp-keepalive"
    BIN="$SUPPORT/rdp-keepalive"
    PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
fi

# --- helpers ------------------------------------------------------------------

# Remove the running job and any process that outlived it. A surviving process
# keeps clicking with stale arguments, which is worse than no service at all.
stop_existing() {
    if [ "$SYSTEM" -eq 1 ]; then
        sudo launchctl asuser "$UID_NOW" launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true
    else
        launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true
    fi

    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -x rdp-keepalive >/dev/null 2>&1 || return 0
        sleep 0.5
    done

    pkill -x rdp-keepalive 2>/dev/null || true
    sleep 1
    # Last resort: a process blocked in an accessibility call may ignore TERM.
    pkill -9 -x rdp-keepalive 2>/dev/null || true
    sleep 0.2
}

bootstrap_job() {
    if [ "$SYSTEM" -eq 1 ]; then
        sudo launchctl asuser "$UID_NOW" launchctl bootstrap "gui/$UID_NOW" "$PLIST" 2>"$ERR"
    else
        launchctl bootstrap "gui/$UID_NOW" "$PLIST" 2>"$ERR"
    fi
}

job_loaded() {
    launchctl print "gui/$UID_NOW/$LABEL" >/dev/null 2>&1
}

# --- calibration --------------------------------------------------------------

# Ask whether the click point is right, and let the user measure it by hand.
# Skipped when there is no terminal (scripts, agents) or --no-probe is given.
calibrate() {
    local bin="$1"
    [ -t 0 ] || return 0
    [ "$NO_PROBE" -eq 1 ] && return 0

    local capture
    if ! capture="$("$bin" --capture 2>/dev/null)" || [ -z "$capture" ]; then
        echo "no RDP session visible; skipping the probe"
        return 0
    fi

    local mode="windowed"
    printf '%s\n' "$capture" | grep -q '(full screen)' && mode="full screen"

    printf '\nProbe the Start button before installing (%s session)? [Y/n] ' "$mode"
    local answer
    read -r answer || return 0
    case "$answer" in n|N) return 0 ;; esac

    while true; do
        local out
        out="$("$bin" --probe --at "$AT" --at-windowed "$AT_WINDOWED" 2>&1 || true)"
        printf '%s\n' "$out" | grep -E '^(session|offset|screen pt)' | sed 's/^/  /'

        if printf '%s' "$out" | grep -q 'did NOT move'; then
            echo "  synthetic input is blocked: grant Accessibility to Terminal.app,"
            echo "  or choose [m]easure (works without permission)."
        fi

        printf '  Cursor on Start? [Y]es, [m]easure by hand, [s]kip: '
        read -r answer || return 0
        case "$answer" in
            ""|y|Y)
                local current
                if [ "$mode" = "full screen" ]; then current="$AT"; else current="$AT_WINDOWED"; fi
                echo "  saved $mode offset $current"
                return 0
                ;;
            m|M)
                printf '  Hover the Start button in the session, then press Enter… '
                read -r _ || return 0
                local measured
                measured="$("$bin" --capture 2>/dev/null | sed -n 's/^offset now  *//p' | head -1)"
                if [ -n "$measured" ]; then
                    if [ "$mode" = "full screen" ]; then AT="$measured"; else AT_WINDOWED="$measured"; fi
                    echo "  using $measured for $mode"
                else
                    echo "  could not read the pointer; try again"
                fi
                ;;
            *) return 0 ;;
        esac
    done
}

# --- install files ------------------------------------------------------------

calibrate "$SOURCE_BIN"

TMP_PLIST="$(mktemp -t rdpk-plist)"
ERR="$(mktemp -t rdpk-err)"
trap 'rm -f "$TMP_PLIST" "$ERR"' EXIT

cat > "$TMP_PLIST" <<PLIST_END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
        <string>--mode</string>
        <string>$MODE</string>
        <string>--at</string>
        <string>$AT</string>
        <string>--at-windowed</string>
        <string>$AT_WINDOWED</string>
        <string>--interval-min</string>
        <string>$INTERVAL_MIN</string>
        <string>--interval-max</string>
        <string>$INTERVAL_MAX</string>
        <string>--gap</string>
        <string>$GAP</string>
        <string>--idle</string>
        <string>$IDLE</string>
        <string>--service</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>30</integer>
    <key>ProcessType</key>
    <string>Background</string>
</dict>
</plist>
PLIST_END

if [ "$SYSTEM" -eq 1 ]; then
    sudo -v
    sudo mkdir -p "$(dirname "$BIN")" "$(dirname "$PLIST")"
    sudo install -m 0755 "$SOURCE_BIN" "$BIN"
    sudo install -m 0644 -o root -g wheel "$TMP_PLIST" "$PLIST"

    # Drop any previous per-user install so only one copy exists.
    launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
    rm -rf "$HOME/Library/Application Support/rdp-keepalive"
else
    mkdir -p "$(dirname "$BIN")" "$(dirname "$PLIST")"
    cp -f "$SOURCE_BIN" "$BIN"
    chmod 755 "$BIN"
    cp -f "$TMP_PLIST" "$PLIST"

    # Drop any previous system-wide install so only one copy exists.
    if [ -f "/Library/LaunchAgents/$LABEL.plist" ] || [ -f "/usr/local/bin/rdp-keepalive" ]; then
        sudo launchctl asuser "$UID_NOW" launchctl bootout "gui/$UID_NOW/$LABEL" 2>/dev/null || true
        sudo rm -f "/Library/LaunchAgents/$LABEL.plist" "/usr/local/bin/rdp-keepalive"
    fi
fi

# --- start it -----------------------------------------------------------------

: > "$ERR"
started=0

stop_existing

if bootstrap_job; then
    started=1
elif grep -qi "already" "$ERR"; then
    # The old job was still tearing down; one retry after a beat.
    sleep 1
    : > "$ERR"
    bootstrap_job && started=1 || true
fi

# A shell outside the GUI login session (SSH, background agent) cannot reach
# gui/<uid>; root can, if it enters the session with `asuser`.
if [ "$started" -eq 0 ] && [ "$SYSTEM" -eq 0 ] && [ -t 0 ] && command -v sudo >/dev/null 2>&1; then
    echo "launchd refused the direct bootstrap:" >&2
    sed 's/^/  /' "$ERR" >&2 || true
    printf 'Retry through sudo (launchctl asuser %s)? [y/N] ' "$UID_NOW"
    read -r reply || reply=""
    case "$reply" in
        y|Y)
            stop_existing
            sudo launchctl asuser "$UID_NOW" launchctl bootstrap "gui/$UID_NOW" "$PLIST" 2>"$ERR" \
                && started=1 || true
            ;;
    esac
fi

# Trust the domain, not the exit code: confirm the job is actually registered.
if [ "$started" -eq 1 ] && ! job_loaded; then
    started=0
fi

if [ "$started" -eq 1 ]; then
    echo "installed and started $LABEL — runs until you run ./uninstall.sh"
    echo "  layout: $([ "$SYSTEM" -eq 1 ] && echo system-wide || echo per-user)"
    echo "  binary: $BIN"
    echo "  plist:  $PLIST"
    echo "  at:     $AT (full screen) / $AT_WINDOWED (windowed)"
    if ! codesign -dv "$BIN" 2>&1 | grep -q "Signature=adhoc"; then
        echo "  signing: stable (Accessibility grant survives rebuilds)"
    else
        echo "  signing: ad-hoc (re-approve Accessibility after rebuilds;"
        echo "           run ./signing/setup.sh once to fix that)"
    fi
    echo "  status: launchctl print gui/$UID_NOW/$LABEL | head -20"
    echo
    echo "It waits quietly until it has Accessibility permission; grant it to"
    echo "  $BIN"
    exit 0
fi

echo "The agent could not be started from this shell." >&2
sed 's/^/  /' "$ERR" >&2 || true
echo >&2

cat >&2 <<MSG
The job definition is in place:
  $PLIST
  $BIN

launchd only accepts gui/$UID_NOW from inside your graphical login session.
  this user:     $USER (uid $UID_NOW)
  console user:  ${CONSOLE_USER:-unknown}

Try, in order:

  1. Start it through your session as root:
       sudo launchctl asuser $UID_NOW launchctl bootstrap gui/$UID_NOW "$PLIST"

  2. Run this installer from Terminal.app on the Mac itself:
       cd "$PWD" && ./install.sh$([ "$SYSTEM" -eq 1 ] && echo " --system")

  3. Run the tool in the foreground to check the click itself:
       "$BIN"
MSG
exit 1
