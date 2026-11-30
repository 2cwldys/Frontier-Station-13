#!/usr/bin/env bash
# Manage FS13 accounts -- Bash counterpart of auth-admin.ps1:
#   ./auth-admin.sh add <username> [--password <pw>] [--email <address>]
#   ./auth-admin.sh passwd <username> [--password <pw>]
#   ./auth-admin.sh lock|unlock|show <username>
#   ./auth-admin.sh list
# Arguments go straight to the service's command line; --config FILE picks
# another authconfig.txt (default config/authconfig.txt).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
. "$SCRIPT_DIR/opendream-env.sh"

# dotnet: the pinned SDK, installed or downloaded into .dotnet/ (opendream-env.sh).
od_find_dotnet || exit 2

AUTH_DLL="$REPO_ROOT/tools/auth/bin/FS13.Auth/FS13.Auth.dll"
if [ ! -f "$AUTH_DLL" ]; then
    "$SCRIPT_DIR/auth-server.sh" --no-run || exit $?
fi

HAS_CONFIG=0
for arg in "$@"; do
    [ "$arg" = "--config" ] && HAS_CONFIG=1
done
if [ "$HAS_CONFIG" -eq 1 ]; then
    exec "$DOTNET" "$AUTH_DLL" "$@"
else
    exec "$DOTNET" "$AUTH_DLL" "$@" --config "$REPO_ROOT/config/authconfig.txt"
fi
