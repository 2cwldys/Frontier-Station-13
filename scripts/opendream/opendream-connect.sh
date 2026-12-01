#!/usr/bin/env bash
# Joins the OpenDream game server running on this machine (opendream-start-all.sh): signs in through
# FS13.Login, which asks for the account, and starts the game client connected to the server (Linux,
# macOS; the bash counterpart of opendream-connect.ps1). Uses this checkout's own builds:
# tools/auth/bin/FS13.Login and the client in engine/bin/Content.Client.
#   ./opendream-connect.sh                         sign in (a saved login: Enter keeps it, F forgets it)
#   ./opendream-connect.sh --forget                forget the saved login first, then ask
#   ./opendream-connect.sh --ss14                  a Space Station 14 account
#   ./opendream-connect.sh --register              create a new FS13 account, then join
#   ./opendream-connect.sh --no-sign-in [name]     no sign-in: joins as localhost@<name> (this machine only;
#                                                  another ckey, so no admin rights)
#   ./opendream-connect.sh --server host:port      another server (default 127.0.0.1:1212)
#   ./opendream-connect.sh --username <name>
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
. "$SCRIPT_DIR/opendream-env.sh"

USERNAME=''
SERVER=''
NO_SIGN_IN=0
LOGIN_FLAGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --forget|--ss14|--register) LOGIN_FLAGS+=("$1"); shift ;;
        --no-sign-in) NO_SIGN_IN=1; shift; if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then USERNAME="$1"; shift; fi ;;
        --server) SERVER="${2:-}"; shift 2 ;;
        --username) USERNAME="${2:-}"; shift 2 ;;
        *) echo "unknown option $1"; exit 2 ;;
    esac
done
ask_yes() { local answer; read -r -p "$1 (y/N) " answer; [ "$answer" = "y" ] || [ "$answer" = "Y" ]; }

od_find_dotnet || exit 2
CLIENT="$REPO_ROOT/engine/bin/Content.Client/OpenDreamClient.dll"
if [ ! -f "$CLIENT" ]; then
    echo "ERROR: no game client at $CLIENT."
    echo "       opendream-start-all.sh builds it when it starts the server; or run: scripts/opendream/build-opendream.sh --build-engine"
    exit 2
fi
LOGIN="$REPO_ROOT/tools/auth/bin/FS13.Login/FS13.Login.dll"
if [ "$NO_SIGN_IN" -eq 0 ] && [ ! -f "$LOGIN" ]; then
    echo ">>> Building FS13.Login (first use)"
    bash "$SCRIPT_DIR/auth-server.sh" --no-run || exit $?
fi

if [ -z "$SERVER" ]; then
    SERVER="127.0.0.1:1212"
    STATUS="$(od_status)"
    if [ -z "$STATUS" ]; then
        echo "The game server on this machine is not answering: not started, or still loading the world."
        echo "Start it with scripts/opendream/opendream-start-all.sh (it says when players can join)."
        ask_yes "Try to join anyway?" || exit 1
    elif [ "${STATUS%% *}" != "1" ]; then
        echo "The game server is still loading the persistent world: joining now can fail or show a half-built station."
        ask_yes "Join anyway?" || exit 1
    else
        read -r _ PLAYERS _ _ <<< "$STATUS"
        echo ">>> Game server: up, $PLAYERS player(s) on"
    fi
fi

if [ "$NO_SIGN_IN" -eq 1 ]; then
    [ -n "$USERNAME" ] || read -r -p "Name to join as (you get localhost@<name>): " USERNAME
    USERNAME="${USERNAME:-tester}"
    echo ">>> Starting the client without a sign-in: $SERVER as localhost@$USERNAME"
    unset ROBUST_AUTH_TOKEN ROBUST_AUTH_USERID ROBUST_AUTH_SERVER ROBUST_AUTH_PUBKEY
    cd "$REPO_ROOT/engine" || exit 2
    exec "$DOTNET" "$CLIENT" --launcher --connect-address "$SERVER" --ss14-address "ss14://$SERVER" --username "$USERNAME"
fi

AUTH="$(sed -n 's/^[[:space:]]*PUBLIC_URL[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p' "$REPO_ROOT/config/authconfig.txt" 2>/dev/null | tail -n 1)"
AUTH="${AUTH:-http://127.0.0.1:5580/}"
case " ${LOGIN_FLAGS[*]:-} " in
    *" --ss14 "*) ;;
    *) if ! curl -fsS -m 3 "$AUTH" >/dev/null 2>&1; then
           echo "The account service ($AUTH) is not answering: start it with opendream-start-all.sh (or auth-server.sh)."
           ask_yes "Go on anyway?" || exit 1
       fi ;;
esac
ARGS=("$LOGIN" --server "$SERVER" --auth "$AUTH" --client "$CLIENT" --no-update)
[ -n "$USERNAME" ] && ARGS+=(--username "$USERNAME")
[ "${#LOGIN_FLAGS[@]}" -gt 0 ] && ARGS+=("${LOGIN_FLAGS[@]}")
echo ">>> FS13.Login: $SERVER, accounts at $AUTH"
exec "$DOTNET" "${ARGS[@]}"
