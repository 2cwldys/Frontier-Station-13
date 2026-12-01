#!/usr/bin/env bash
# Runs the game on OpenDream from this checkout (Linux, macOS; the bash counterpart of run-opendream.ps1):
# the engine server from engine/bin (build-opendream.sh --build-engine) on the compiled aurorastation.json
# (build-opendream.sh). Players join on port 1212. Stop it with Ctrl+C.
#
#   ./run-opendream.sh                            Space Station 14 accounts
#   ./run-opendream.sh --auth-server own          this repository's account service (auth-server.sh), its
#                                                 PUBLIC_URL in config/authconfig.txt
#   ./run-opendream.sh --auth-server https://auth.example.org/
#   ./run-opendream.sh --port 27016 --no-local-bypass
# Anything else is passed to the server (--cvar name=value ...).
#
# The Discord status bot (scripts/discord_status_bot.py) is started just before the server, as the game
# itself does on BYOND, and stopped when this script exits. It starts only with
# config/discord_status_bot.json present and DISCORD_STATUS_BOT_AUTOSTART defined in
# code/_compile_options.dm, and not while another copy runs on this machine.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
. "$SCRIPT_DIR/opendream-env.sh"

PORT=0
DISCORD_BOT=0
AUTH_SERVER=''
NO_LOCAL_BYPASS=0
EXTRA=()
while [ $# -gt 0 ]; do
    case "$1" in
        --port) PORT="${2:-0}"; shift 2 ;;
        --auth-server) AUTH_SERVER="${2:-}"; shift 2 ;;
        --no-local-bypass) NO_LOCAL_BYPASS=1; shift ;;
        --database) export FS13_DB_DATABASE="${2:-}"; shift 2 ;;
        --discord-bot) DISCORD_BOT=1; shift ;;
        *) EXTRA+=("$1"); shift ;;
    esac
done

od_find_dotnet || exit 2
ENGINE_BIN=''
for dir in "${OPENDREAM_BIN_DIR:-}" "$REPO_ROOT/engine/bin" "$REPO_ROOT/../Frontier-Station-13-OpenDream/bin" "$REPO_ROOT/../OpenDream/bin"; do
    if [ -n "$dir" ] && [ -f "$dir/Content.Server/OpenDreamServer.dll" ]; then
        ENGINE_BIN="$(cd "$dir" && pwd)"
        break
    fi
done
if [ -z "$ENGINE_BIN" ]; then
    echo "ERROR: OpenDreamServer.dll not found. Build the engine first (scripts/opendream/build-opendream.sh --build-engine) or set OPENDREAM_BIN_DIR."
    exit 2
fi
JSON="$REPO_ROOT/aurorastation.json"
if [ ! -f "$JSON" ]; then
    echo "ERROR: aurorastation.json not found. Compile first: scripts/opendream/build-opendream.sh"
    exit 2
fi

# With SQL_ENABLED on, this server loads and saves the database named in config/dbconfig.txt. Run against
# the database a live server uses, two servers would load and save the same world over each other.
if grep -Eq '^[[:space:]]*SQL_ENABLED([[:space:]]|$)' "$REPO_ROOT/config/config.txt" 2>/dev/null; then
    db_value() { sed -n "s/^[[:space:]]*$1[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p" "$REPO_ROOT/config/dbconfig.txt" 2>/dev/null | tail -n 1; }
    echo
    DB_NAME="$(db_value DATABASE)"
    # The game reads FS13_DB_DATABASE on OpenDream only (GetDBConfig in dbcore.dm): a copy of the database.
    [ -n "${FS13_DB_DATABASE:-}" ] && DB_NAME="$FS13_DB_DATABASE (instead of $DB_NAME)"
    echo "WARNING: this server will load and save the database $DB_NAME on $(db_value ADDRESS):$(db_value PORT) (config/dbconfig.txt)."
    echo "         If a live BYOND server uses that database, press Ctrl+C now: two servers would overwrite each other."
    echo "         For a test, comment out SQL_ENABLED in config/config.txt or point config/dbconfig.txt at a test schema."
    echo "         Starting in 10 seconds..."
    sleep 10
fi

ARGS=("$ENGINE_BIN/Content.Server/OpenDreamServer.dll" --cvar "opendream.json_path=$JSON")
[ "$PORT" -gt 0 ] 2>/dev/null && ARGS+=(--cvar "net.port=$PORT")
if [ "$AUTH_SERVER" = "own" ]; then
    AUTH_SERVER="$(sed -n 's/^[[:space:]]*PUBLIC_URL[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p' "$REPO_ROOT/config/authconfig.txt" 2>/dev/null | tail -n 1)"
    if [ -z "$AUTH_SERVER" ]; then
        echo "ERROR: --auth-server own needs a PUBLIC_URL line in config/authconfig.txt"
        exit 2
    fi
fi
if [ -n "$AUTH_SERVER" ]; then
    case "$AUTH_SERVER" in */) ;; *) AUTH_SERVER="$AUTH_SERVER/" ;; esac
    ARGS+=(--cvar "auth.server=$AUTH_SERVER")
fi
[ "$NO_LOCAL_BYPASS" -eq 1 ] && ARGS+=(--cvar auth.allowlocal=false)
# Advertise which engine build this server belongs to (build.fork_id): FS13.Login compares it with the
# client folder it has and fetches a newer one.
ENGINE_ROOT="$(dirname "$ENGINE_BIN")"
ENGINE_SHA="$(git -C "$ENGINE_ROOT" rev-parse --short HEAD 2>/dev/null)"
[ -n "$ENGINE_SHA" ] && ARGS+=(--cvar "build.fork_id=fs13-$ENGINE_SHA")
[ "${#EXTRA[@]}" -gt 0 ] && ARGS+=("${EXTRA[@]}")

# ---- the Discord status bot ----
BOT_PIDFILE="$REPO_ROOT/data/discord_status_bot.pid"
BOT_LOCKFILE="$REPO_ROOT/data/discord_status_bot.lock"
BOT_PID=""
PYTHON="$(od_python)"
if [ -n "${FS13_DB_DATABASE:-}" ] && [ "$DISCORD_BOT" -eq 0 ]; then
    # A test server on a database copy must not report itself through the live server's Discord bot.
    echo "Discord status bot: not started -- this server runs on a database copy ($FS13_DB_DATABASE). Add --discord-bot to start it anyway."
elif [ ! -f "$REPO_ROOT/config/discord_status_bot.json" ]; then
    echo "Discord status bot: no config/discord_status_bot.json -- not starting."
elif ! grep -Eq '^[[:space:]]*#define[[:space:]]+DISCORD_STATUS_BOT_AUTOSTART([[:space:]]|$)' "$REPO_ROOT/code/_compile_options.dm" 2>/dev/null; then
    echo "Discord status bot: DISCORD_STATUS_BOT_AUTOSTART is not defined in code/_compile_options.dm -- not starting."
elif [ -z "$PYTHON" ]; then
    echo "Discord status bot: no Python 3 found (Python with discord.py is needed) -- not starting."
else
    OLD_PID="$(cat "$BOT_PIDFILE" 2>/dev/null)"
    if [ -n "$OLD_PID" ] && [ -r "/proc/$OLD_PID/cmdline" ] && tr '\0' ' ' < "/proc/$OLD_PID/cmdline" | grep -q 'discord_status_bot\.py.*--managed'; then
        kill "$OLD_PID" 2>/dev/null; sleep 1; kill -9 "$OLD_PID" 2>/dev/null
        echo "Discord status bot: stopped PID $OLD_PID, left running by an earlier server in this folder."
    fi
    if pgrep -f 'discord_status_bot\.py' >/dev/null 2>&1; then
        echo "Discord status bot: another copy is running on this machine -- not starting a second one."
    else
        rm -f "$BOT_PIDFILE" "$BOT_LOCKFILE"
        mkdir -p "$REPO_ROOT/data"
        nohup "$PYTHON" "$REPO_ROOT/scripts/discord_status_bot.py" --managed --engine opendream >> "$REPO_ROOT/data/discord_status_bot.log" 2>&1 &
        BOT_PID=$!
        echo "Discord status bot: launch requested. Check data/discord_status_bot.log for whether it connected."
    fi
fi
stop_discord_bot() {
    [ -n "$BOT_PID" ] || return 0
    kill "$BOT_PID" 2>/dev/null && echo "Discord status bot: stopped PID $BOT_PID."
    for f in "$BOT_PIDFILE" "$BOT_LOCKFILE"; do
        [ "$(cat "$f" 2>/dev/null)" = "$BOT_PID" ] && rm -f "$f"
    done
    return 0
}
trap stop_discord_bot EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Robust resolves its own Resources/ and bin/ relative to the working directory: the engine root.
cd "$ENGINE_ROOT" || exit 2
echo ">>> cd $ENGINE_ROOT"
echo ">>> $DOTNET ${ARGS[*]}"
"$DOTNET" "${ARGS[@]}"
