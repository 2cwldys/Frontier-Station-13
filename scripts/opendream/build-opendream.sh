#!/usr/bin/env bash
# Builds the game for OpenDream -- Bash counterpart of build-opendream.ps1
# (Linux hosts, CI). Never touches the BYOND build. See that file for the full
# description; options and output format are the same:
#
#   ./build-opendream.sh                    # tgui bundles if missing, then DMCompiler
#   ./build-opendream.sh --build-engine     # dotnet build the engine submodule first
#   ./build-opendream.sh --compile-only     # skip tgui
#   ./build-opendream.sh --tgui             # always rebuild tgui
#   ./build-opendream.sh --suppress         # hide unimplemented-proc warnings (CI lint style)
#   ./build-opendream.sh --warning-lines 40
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
LOG_FILE="$SCRIPT_DIR/build-opendream.log"

BUILD_ENGINE=0
TGUI=0
COMPILE_ONLY=0
SUPPRESS=0
WARNING_LINES=0
while [ $# -gt 0 ]; do
    case "$1" in
        --build-engine) BUILD_ENGINE=1 ;;
        --tgui) TGUI=1 ;;
        --compile-only) COMPILE_ONLY=1 ;;
        --suppress) SUPPRESS=1 ;;
        --warning-lines) shift; WARNING_LINES="${1:-0}" ;;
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

find_engine_bin() {
    local dirs=()
    [ -n "${OPENDREAM_BIN_DIR:-}" ] && dirs+=("$OPENDREAM_BIN_DIR")
    dirs+=("$REPO_ROOT/engine/bin")
    dirs+=("$(dirname "$REPO_ROOT")/Frontier-Station-13-OpenDream/bin")
    dirs+=("$(dirname "$REPO_ROOT")/OpenDream/bin")
    for dir in "${dirs[@]}"; do
        if [ -f "$dir/DMCompiler/DMCompiler.dll" ]; then echo "$dir"; return; fi
    done
}

echo "build-opendream started $(date -Iseconds)" > "$LOG_FILE"

DOTNET="$(find_dotnet)"
if [ -z "$DOTNET" ]; then
    echo "ERROR: dotnet not found. Install the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION), or set DOTNET_ROOT / DOTNET_EXE."
    exit 2
fi

# ---- 1. engine ----
if [ "$BUILD_ENGINE" = 1 ]; then
    ENGINE_DIR="$REPO_ROOT/engine"
    if [ ! -f "$ENGINE_DIR/DMCompiler/DMCompiler.csproj" ]; then
        echo "ERROR: engine/ submodule is empty. Run: git submodule update --init --recursive"
        exit 2
    fi
    for project in DMCompiler/DMCompiler.csproj OpenDreamServer/OpenDreamServer.csproj; do
        echo ">>> dotnet build $project (Release)"
        (cd "$ENGINE_DIR" && "$DOTNET" build "$project" -c Release -nodeReuse:false 2>&1 | tee -a "$LOG_FILE")
        if [ "${PIPESTATUS[0]}" != 0 ]; then
            echo "ERROR: engine build failed ($project). See $LOG_FILE"
            exit 1
        fi
    done
fi

ENGINE_BIN="$(find_engine_bin)"
if [ -z "$ENGINE_BIN" ]; then
    echo "ERROR: OpenDream binaries not found. Run with --build-engine (after git submodule update --init --recursive), or set OPENDREAM_BIN_DIR to a built engine's bin folder."
    exit 2
fi
COMPILER="$ENGINE_BIN/DMCompiler/DMCompiler.dll"
echo ">>> Engine binaries: $ENGINE_BIN"

# ---- 2. tgui ----
if [ "$COMPILE_ONLY" != 1 ]; then
    if [ "$TGUI" = 1 ] || [ ! -f "$REPO_ROOT/tgui/public/tgui.bundle.js" ]; then
        echo ">>> Building tgui bundles (Juke: tgui)"
        (cd "$REPO_ROOT" && bash tools/build/build.sh tgui 2>&1 | tee -a "$LOG_FILE")
        if [ "${PIPESTATUS[0]}" != 0 ]; then
            echo "ERROR: tgui build failed. See $LOG_FILE"
            exit 1
        fi
    else
        echo ">>> tgui bundles present, skipping (use --tgui to rebuild)"
    fi
fi

# ---- 3. compile ----
BYOND_MAJOR="$(sed -n 's/^export BYOND_MAJOR=\([0-9]*\).*/\1/p' "$REPO_ROOT/dependencies.sh" | head -1)"
BYOND_MINOR="$(sed -n 's/^export BYOND_MINOR=\([0-9]*\).*/\1/p' "$REPO_ROOT/dependencies.sh" | head -1)"

ARGS=("$COMPILER")
[ -n "$BYOND_MAJOR" ] && [ -n "$BYOND_MINOR" ] && ARGS+=("--version=$BYOND_MAJOR.$BYOND_MINOR")
[ "$SUPPRESS" = 1 ] && ARGS+=("--suppress-unimplemented")
ARGS+=("--define=CBT" "aurorastation.dme")

echo ">>> $DOTNET ${ARGS[*]}"
COMPILE_LOG="$(mktemp)"
(cd "$REPO_ROOT" && "$DOTNET" "${ARGS[@]}" 2>&1 | tee "$COMPILE_LOG" | tee -a "$LOG_FILE")
EXIT_CODE=${PIPESTATUS[0]}

ERROR_COUNT=$(grep -c '^Error OD[0-9]' "$COMPILE_LOG" || true)
WARNING_COUNT=$(grep -c '^Warning OD[0-9]' "$COMPILE_LOG" || true)

echo
echo '===== BUILD-OPENDREAM SUMMARY ====='
if [ "$EXIT_CODE" = 0 ] && [ "$ERROR_COUNT" = 0 ]; then
    echo "RESULT: CLEAN ($WARNING_COUNT warnings)"
else
    echo "RESULT: FAILED ($ERROR_COUNT errors, $WARNING_COUNT warnings)"
    grep '^Error OD[0-9]' "$COMPILE_LOG" || true
fi
if [ "$WARNING_COUNT" != 0 ]; then
    echo
    echo 'Warnings by category:'
    grep '^Warning OD[0-9]' "$COMPILE_LOG" | sed -E 's/^Warning (OD[0-9]+) at [^ ]+ /\1 /' | sort | uniq -c | sort -rn
    if [ "$WARNING_LINES" -gt 0 ]; then
        echo
        grep '^Warning OD[0-9]' "$COMPILE_LOG" | head -n "$WARNING_LINES"
    fi
fi
rm -f "$COMPILE_LOG"
echo "Output: aurorastation.json"
echo "Full log: $LOG_FILE"
echo '==================================='
echo

if [ "$EXIT_CODE" = 0 ] && [ "$ERROR_COUNT" = 0 ]; then exit 0; else exit 1; fi
