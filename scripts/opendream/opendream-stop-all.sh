#!/usr/bin/env bash
# Stops what opendream-start-all.sh started, without losing the world (Linux, macOS; the bash
# counterpart of opendream-stop-all.ps1).
# The game saves the world every 30 minutes; stopping the server process does not save. So the game
# server is stopped right after a save: a save in progress is waited for, a save in the last 2 minutes
# stops it at once, otherwise it waits for the next one (an admin's "Force Persistence Save" in game ends
# the wait). --now stops without waiting, losing what changed since the last save.
# The server gets SIGTERM, so run-opendream.sh also stops the Discord status bot; then the account
# service; then the database container (--keep-database keeps it).
#   ./opendream-stop-all.sh [--now] [--keep-database]
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
. "$SCRIPT_DIR/opendream-env.sh"

NOW=0
KEEP_DB=0
while [ $# -gt 0 ]; do
    case "$1" in
        --now) NOW=1 ;;
        --keep-database) KEEP_DB=1 ;;
        *) echo "unknown option $1 (--now, --keep-database)"; exit 2 ;;
    esac
    shift
done
AUTH_PIDFILE="$REPO_ROOT/data/auth-server.pid"
SERVER_PIDFILE="$REPO_ROOT/data/opendream-server.pid"
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }

# SIGTERM to the process group a start-all script started (setsid: the group id is its pid), then waits.
stop_group() {
    local pid="$1" seconds="$2" i
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    for i in $(seq 1 "$seconds"); do
        alive "$pid" || return 0
        sleep 1
    done
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    return 1
}

# ---- 1. game server ----
SERVER_PID="$(cat "$SERVER_PIDFILE" 2>/dev/null)"
if ! alive "$SERVER_PID"; then
    echo ">>> Game server: not running (as started by opendream-start-all.sh)"
else
    STATUS="$(od_status)"
    if [ -z "$STATUS" ]; then
        echo ">>> Game server: running but not answering (still booting?); nothing to save yet"
    elif [ "$NOW" -eq 1 ]; then
        echo ">>> Game server: --now, stopping without a save"
    else
        echo ">>> Game server: stopping right after a save"
        START=$(date +%s)
        while STATUS="$(od_status)" && [ -n "$STATUS" ]; do
            read -r _ _ SAVING AGO <<< "$STATUS"
            if [ "$SAVING" = "0" ] && [ "$AGO" -ge 0 ] 2>/dev/null && [ "$AGO" -le 120 ]; then
                echo "    saved $AGO seconds ago: stopping"
                break
            fi
            if [ "$SAVING" = "1" ]; then WHY="a save is running"
            elif [ "$AGO" -lt 0 ] 2>/dev/null; then WHY="no save yet this round"
            else WHY="last save $((AGO / 60)) minutes ago; the next comes within $((30 - AGO / 60 < 0 ? 0 : 30 - AGO / 60)) minutes"; fi
            ELAPSED=$(( $(date +%s) - START ))
            printf '    %02d:%02d  waiting: %s. An admin'"'"'s Force Persistence Save in game ends the wait; Ctrl+C here cancels.\n' $((ELAPSED / 60)) $((ELAPSED % 60)) "$WHY"
            sleep 15
        done
    fi
    stop_group "$SERVER_PID" 90 || echo "    it did not stop within 90 seconds: ended it"
    rm -f "$SERVER_PIDFILE"
    echo "    game server stopped"
fi

# ---- 2. account service ----
AUTH_PID="$(cat "$AUTH_PIDFILE" 2>/dev/null)"
if ! alive "$AUTH_PID"; then
    echo ">>> Account service: not running (as started by opendream-start-all.sh)"
else
    echo ">>> Account service: stopping"
    stop_group "$AUTH_PID" 20 >/dev/null
    rm -f "$AUTH_PIDFILE"
    echo "    account service stopped"
fi

# ---- 3. database ----
if [ "$KEEP_DB" -eq 1 ]; then
    echo ">>> Database: kept running (--keep-database)"
elif pgrep -x DreamDaemon >/dev/null 2>&1; then
    echo ">>> Database: kept running, a BYOND server (DreamDaemon) is running and may use it"
elif ! docker info >/dev/null 2>&1; then
    echo ">>> Database: Docker is not running, nothing to stop"
else
    echo ">>> Database: stopping"
    bash "$REPO_ROOT/scripts/db_stop.sh"
fi
echo "Everything is stopped."
