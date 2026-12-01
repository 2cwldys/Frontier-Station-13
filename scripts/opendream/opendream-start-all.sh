#!/usr/bin/env bash
# Starts everything a Frontier Station 13 OpenDream server needs, in one go (Linux, macOS; the bash
# counterpart of opendream-start-all.ps1):
#   1. the database (only with SQL_ENABLED in config/config.txt): scripts/db_start.sh (needs Docker);
#   2. the account service (auth-server.sh), in the background, log data/logs/auth-server.log;
#   3. the game server (run-opendream.sh --auth-server own, which starts the Discord status bot), in the
#      background, log data/logs/opendream-server.log; waits until the game reports persistence_ready.
#      The boot is heavy (10 to 20 minutes), so it runs on four cores and holds the heavy-job lock
#      (opendream-env.sh) until the server is up.
# Anything already running is left as it is. Stop everything with opendream-stop-all.sh.
#   ./opendream-start-all.sh [--port N]
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
. "$SCRIPT_DIR/opendream-env.sh"

PORT=0
# The database the game server loads and saves: the copy opendream-db-copy.sh makes, unless --live-database.
DATABASE="aurora_persist_od"
DISCORD_BOT_ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --port) PORT="${2:-0}"; shift 2 ;;
        --database) DATABASE="${2:-}"; shift 2 ;;
        --live-database) DATABASE=""; shift ;;
        --discord-bot) DISCORD_BOT_ARG="--discord-bot"; shift ;;
        *) echo "unknown option $1 (--port N, --database NAME, --live-database)"; exit 2 ;;
    esac
done
LOGS="$REPO_ROOT/data/logs"
mkdir -p "$LOGS"
AUTH_PIDFILE="$REPO_ROOT/data/auth-server.pid"
SERVER_PIDFILE="$REPO_ROOT/data/opendream-server.pid"
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }

# ---- 1. database ----
if grep -Eq '^[[:space:]]*SQL_ENABLED([[:space:]]|$)' "$REPO_ROOT/config/config.txt" 2>/dev/null; then
    echo ">>> Database"
    if ! docker info >/dev/null 2>&1; then
        echo "ERROR: Docker is not running (or this user may not use it). Start it, then run this again."
        exit 1
    fi
    bash "$REPO_ROOT/scripts/db_start.sh" || { echo "ERROR: the database did not start (see above)."; exit 1; }
else
    echo ">>> Database: SQL_ENABLED is off in config/config.txt, none needed"
fi

# ---- 2. account service ----
if alive "$(cat "$AUTH_PIDFILE" 2>/dev/null)"; then
    echo ">>> Account service: already running (PID $(cat "$AUTH_PIDFILE"))"
else
    echo ">>> Account service: starting, log data/logs/auth-server.log"
    setsid nohup bash "$SCRIPT_DIR/auth-server.sh" >> "$LOGS/auth-server.log" 2>&1 < /dev/null &
    echo $! > "$AUTH_PIDFILE"
fi
PUBLIC_URL="$(sed -n 's/^[[:space:]]*PUBLIC_URL[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p' "$REPO_ROOT/config/authconfig.txt" 2>/dev/null | tail -n 1)"
LISTEN_PORT="$(sed -n 's/^[[:space:]]*LISTEN[[:space:]][[:space:]]*[^[:space:]]*:\([0-9][0-9]*\).*/\1/p' "$REPO_ROOT/config/authconfig.txt" 2>/dev/null | tail -n 1)"
LISTEN_PORT="${LISTEN_PORT:-5580}"
AUTH_UP=0
for _ in $(seq 1 60); do
    if curl -fsS -m 3 "http://127.0.0.1:$LISTEN_PORT/" >/dev/null 2>&1; then AUTH_UP=1; break; fi
    sleep 3
done
if [ "$AUTH_UP" -eq 1 ]; then echo "    answering on port $LISTEN_PORT; players use ${PUBLIC_URL:-http://127.0.0.1:$LISTEN_PORT/}"
else echo "WARNING: the account service is not answering on port $LISTEN_PORT yet: see data/logs/auth-server.log"; fi

# ---- 3. game server ----
GAME_PORT=1212
[ "$PORT" -gt 0 ] 2>/dev/null && GAME_PORT="$PORT"
if od_status >/dev/null 2>&1 || alive "$(cat "$SERVER_PIDFILE" 2>/dev/null)"; then
    echo ">>> Game server: already running"
else
    od_heavy_enter "game server boot"
    trap od_heavy_exit EXIT
    # The server hands players the game client from engine/bin/Content.Client (hybrid ACZ), and fails a
    # joining player's connection when it is missing (a package build for another system empties it).
    if [ ! -f "$REPO_ROOT/engine/bin/Content.Client/OpenDreamClient.dll" ]; then
        echo ">>> The game client in engine/bin/Content.Client is missing: building it (a minute or two)"
        od_find_dotnet || exit 2
        $(od_four_cores) "$DOTNET" build "$REPO_ROOT/engine/OpenDreamClient/OpenDreamClient.csproj" -c Release -m:1 -nodeReuse:false -v:m \
            || { echo "ERROR: building the game client failed (see above)."; exit 1; }
    fi
    echo ">>> Game server: starting, log data/logs/opendream-server.log (the Discord status bot starts with it)"
    SERVER_ARGS=(--auth-server own)
    [ "$PORT" -gt 0 ] 2>/dev/null && SERVER_ARGS+=(--port "$PORT")
    [ -n "$DISCORD_BOT_ARG" ] && SERVER_ARGS+=("$DISCORD_BOT_ARG")
    if [ -n "$DATABASE" ]; then
        SERVER_ARGS+=(--database "$DATABASE")
        echo "    Database: $DATABASE (the copy; the live database is untouched)"
    else
        echo "    Database: the live one, config/dbconfig.txt"
    fi
    # shellcheck disable=SC2046
    setsid nohup $(od_four_cores) bash "$SCRIPT_DIR/run-opendream.sh" "${SERVER_ARGS[@]}" >> "$LOGS/opendream-server.log" 2>&1 < /dev/null &
    SERVER_PID=$!
    echo "$SERVER_PID" > "$SERVER_PIDFILE"
    echo "    Waiting until players can join (10 to 20 minutes)."
    START=$(date +%s)
    READY=0
    while alive "$SERVER_PID" && [ $(( $(date +%s) - START )) -lt 2700 ]; do
        sleep 15
        STATUS="$(od_status)"
        if [ "${STATUS%% *}" = "1" ]; then READY=1; break; fi
        ELAPSED=$(( $(date +%s) - START ))
        printf '    %02d:%02d  %s\n' $((ELAPSED / 60)) $((ELAPSED % 60)) "$([ -n "$STATUS" ] && echo 'world loaded, persistence still loading' || echo starting)"
    done
    od_heavy_exit
    # The four-core limit is for the boot only: in play the server and everything under it get every core.
    if [ "$READY" -eq 1 ] && command -v taskset >/dev/null 2>&1; then
        for pid in $(pgrep -g "$SERVER_PID" 2>/dev/null); do
            taskset -a -p -c "0-$(( $(nproc) - 1 ))" "$pid" >/dev/null 2>&1
        done
    fi
    if [ "$READY" -eq 1 ]; then
        ELAPSED=$(( $(date +%s) - START ))
        printf 'READY after %02d:%02d.\n' $((ELAPSED / 60)) $((ELAPSED % 60))
    elif ! alive "$SERVER_PID"; then
        echo "ERROR: the game server stopped during the boot; see data/logs/opendream-server.log"
        exit 1
    else
        echo "WARNING: not ready after 45 minutes; see data/logs/opendream-server.log"
    fi
fi

echo
echo "===== RUNNING ====="
echo "Game server:      127.0.0.1:$GAME_PORT on this machine; others use its address, port $GAME_PORT (UDP and TCP)"
echo "Account service:  ${PUBLIC_URL:-http://127.0.0.1:$LISTEN_PORT/}"
echo "Join:             ./opendream-connect.sh (FS13.Login), or the Space Station 14 launcher"
echo "Stop everything:  ./opendream-stop-all.sh"
echo "==================="
