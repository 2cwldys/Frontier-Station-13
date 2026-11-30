#!/usr/bin/env bash
# Starts the FS13 account service (tools/auth/FS13.Auth) -- Bash counterpart of
# auth-server.ps1 (Linux hosts). Builds FS13.Auth and FS13.Login the first time
# or with --build, then serves on config/authconfig.txt.
#
#   ./auth-server.sh                # build if needed, then serve
#   ./auth-server.sh --build        # rebuild both tools first
#   ./auth-server.sh --config FILE  # another authconfig.txt
#   ./auth-server.sh --no-run       # only build
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD=0
NO_RUN=0
CONFIG="$REPO_ROOT/config/authconfig.txt"
while [ $# -gt 0 ]; do
    case "$1" in
        --build) BUILD=1 ;;
        --no-run) NO_RUN=1 ;;
        --config) shift; CONFIG="${1:-}" ;;
        *) echo "unknown option: $1"; exit 2 ;;
    esac
    shift
done

find_dotnet() {
    if [ -n "${DOTNET_EXE:-}" ] && [ -x "$DOTNET_EXE" ]; then echo "$DOTNET_EXE"; return; fi
    if [ -n "${DOTNET_ROOT:-}" ]; then
        for candidate in "$DOTNET_ROOT/dotnet" "$DOTNET_ROOT/dotnet.exe"; do
            if [ -x "$candidate" ]; then echo "$candidate"; return; fi
        done
    fi
    command -v dotnet 2>/dev/null
}

DOTNET="$(find_dotnet)"
if [ -z "$DOTNET" ]; then
    echo "ERROR: dotnet not found. Install the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION), or set DOTNET_ROOT / DOTNET_EXE."
    exit 2
fi

AUTH_DLL="$REPO_ROOT/tools/auth/bin/FS13.Auth/FS13.Auth.dll"
if [ "$BUILD" -eq 1 ] || [ ! -f "$AUTH_DLL" ]; then
    for project in tools/auth/FS13.Auth/FS13.Auth.csproj tools/auth/FS13.Login/FS13.Login.csproj; do
        echo ">>> dotnet build $project (Release)"
        if ! "$DOTNET" build "$REPO_ROOT/$project" -c Release -nodeReuse:false; then
            echo "ERROR: build failed: $project"
            exit 1
        fi
    done
fi
[ "$NO_RUN" -eq 1 ] && exit 0

if [ ! -f "$CONFIG" ]; then
    echo "ERROR: $CONFIG not found. Copy config/example/authconfig.txt there and edit it."
    exit 2
fi
echo ">>> $DOTNET $AUTH_DLL serve --config $CONFIG"
exec "$DOTNET" "$AUTH_DLL" serve --config "$CONFIG"
