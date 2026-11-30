# Shared by the OpenDream bash scripts (source it: . "$SCRIPT_DIR/opendream-env.sh",
# after setting REPO_ROOT). The bash counterpart of opendream-env.ps1: keeps the
# toolchain inside this repository, so the scripts work from a plain clone on
# Linux or macOS:
#   * the .NET SDK pinned in dependencies.sh (DOTNET_SDK_VERSION). An installed
#     SDK of that major version or newer is used when there is one; otherwise the
#     pinned SDK is downloaded once into .dotnet/<os>-<arch>/ here (gitignored,
#     about 220 MB to download) with curl or wget.
#   * the engine is the engine/ submodule. If it or its own submodules
#     (RobustToolbox) are missing, they are fetched with
#     git submodule update --init --recursive.
# OPENDREAM_ENGINE_DIR and DOTNET_EXE / DOTNET_ROOT override either.
#
# od_find_dotnet sets DOTNET; od_engine_source sets ENGINE_DIR. Both report on
# stderr and return non-zero when they cannot.

od_pinned_dotnet() {
    local version
    version="$(sed -n 's/^export DOTNET_SDK_VERSION=\([0-9][0-9.]*\).*/\1/p' "$REPO_ROOT/dependencies.sh" | head -n 1)"
    echo "${version:-10.0.404}"
}

# This machine's .NET runtime identifier: linux-x64, linux-arm64, linux-musl-x64, osx-arm64, ...
od_rid() {
    local os arch
    case "$(uname -s)" in
        Linux)
            os=linux
            if ldd --version 2>&1 | grep -qi musl; then os=linux-musl; fi
            ;;
        Darwin) os=osx ;;
        *) os=unknown ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64) arch=x64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) arch="$(uname -m)" ;;
    esac
    echo "$os-$arch"
}

# od_sdk_ok <dotnet> <major>: that dotnet has an SDK of that major version or newer.
od_sdk_ok() {
    [ -n "$1" ] && [ -x "$1" ] || return 1
    "$1" --list-sdks 2>/dev/null | awk -F. -v major="$2" '$1 + 0 >= major { found = 1 } END { exit !found }'
}

# od_install_dotnet <version> <folder>
od_install_dotnet() {
    local version="$1" dest="$2" rid archive url
    rid="$(od_rid)"
    case "$rid" in
        linux-x64|linux-arm64|linux-musl-x64|linux-musl-arm64|osx-x64|osx-arm64) ;;
        *)
            echo "ERROR: there is no .NET SDK download for this system ($(uname -s) $(uname -m)); install .NET $version yourself and set DOTNET_ROOT." >&2
            return 1
            ;;
    esac
    archive="$dest/dotnet-sdk-$version-$rid.tar.gz"
    url="https://builds.dotnet.microsoft.com/dotnet/Sdk/$version/dotnet-sdk-$version-$rid.tar.gz"
    mkdir -p "$dest" || return 1
    if [ ! -f "$archive" ]; then
        echo ">>> No .NET $version SDK found: downloading it once into ${dest#"$REPO_ROOT"/}/ (about 220 MB)" >&2
        if command -v curl >/dev/null 2>&1; then
            curl -fL --retry 3 -C - -o "$archive.part" "$url" >&2
        elif command -v wget >/dev/null 2>&1; then
            wget -c -O "$archive.part" "$url" >&2
        else
            echo "ERROR: downloading .NET needs curl or wget; install one of them (e.g. sudo apt install curl), or install .NET $version yourself." >&2
            return 1
        fi
        if [ $? -ne 0 ]; then
            echo "ERROR: downloading $url failed; run again to resume." >&2
            return 1
        fi
        mv "$archive.part" "$archive" || return 1
    fi
    if ! tar -xzf "$archive" -C "$dest"; then
        rm -f "$archive"
        echo "ERROR: unpacking the .NET SDK failed; run again to download it anew." >&2
        return 1
    fi
    rm -f "$archive"
}

# Sets DOTNET to the dotnet to use, and exports DOTNET_ROOT and PATH so that every process
# the scripts start (MSBuild and its workers) uses the same one.
od_find_dotnet() {
    local version major local_dir local_exe windows_exe='' candidate found=''
    version="$(od_pinned_dotnet)"
    major="${version%%.*}"
    local_dir="$REPO_ROOT/.dotnet/$(od_rid)"
    local_exe="$local_dir/dotnet"
    # The Windows SDK the .ps1 scripts install, for bash on Windows (Git Bash, MSYS, Cygwin) only: WSL can
    # start dotnet.exe too, but that dotnet cannot read Linux paths.
    case "$(uname -s)" in
        MINGW*|MSYS*|CYGWIN*) windows_exe="$REPO_ROOT/.dotnet/dotnet.exe" ;;
    esac
    for candidate in "${DOTNET_EXE:-}" "$local_exe" "${DOTNET_ROOT:+$DOTNET_ROOT/dotnet}" "$(command -v dotnet 2>/dev/null)" "$windows_exe"; do
        if od_sdk_ok "$candidate" "$major"; then found="$candidate"; break; fi
    done
    if [ -z "$found" ]; then
        case "$(uname -s)" in
            MINGW*|MSYS*|CYGWIN*)
                echo "ERROR: no .NET $major SDK found. On Windows, run the .bat version of this script once: it installs .NET into .dotnet\\ for these scripts too." >&2
                return 1
                ;;
        esac
        od_install_dotnet "$version" "$local_dir" || return 1
        if ! od_sdk_ok "$local_exe" "$major"; then
            echo "ERROR: the .NET SDK in ${local_dir#"$REPO_ROOT"/}/ does not work; delete that folder and run again." >&2
            return 1
        fi
        found="$local_exe"
    fi
    DOTNET_ROOT="$(cd "$(dirname "$found")" && pwd)"
    export DOTNET_ROOT
    case ":$PATH:" in
        *":$DOTNET_ROOT:"*) ;;
        *) PATH="$DOTNET_ROOT:$PATH"; export PATH ;;
    esac
    export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 MSBUILDDISABLENODEREUSE=1
    DOTNET="$found"
}

od_engine_complete() {
    [ -f "$1/OpenDreamClient/OpenDreamClient.csproj" ] && [ -f "$1/RobustToolbox/Robust.Client/Robust.Client.csproj" ]
}

# Sets ENGINE_DIR to the engine source: the engine/ submodule, complete with RobustToolbox.
od_engine_source() {
    if [ -n "${OPENDREAM_ENGINE_DIR:-}" ]; then
        if ! od_engine_complete "$OPENDREAM_ENGINE_DIR"; then
            echo "ERROR: OPENDREAM_ENGINE_DIR ($OPENDREAM_ENGINE_DIR) is not a complete OpenDream checkout." >&2
            return 1
        fi
        ENGINE_DIR="$(cd "$OPENDREAM_ENGINE_DIR" && pwd)"
        return 0
    fi
    ENGINE_DIR="$REPO_ROOT/engine"
    if ! od_engine_complete "$ENGINE_DIR"; then
        if ! command -v git >/dev/null 2>&1; then
            echo "ERROR: git is needed to fetch the engine submodule; install git (e.g. sudo apt install git) and run again." >&2
            return 1
        fi
        echo ">>> Fetching the engine: the engine/ submodule and its own submodules (the first time takes a few minutes)" >&2
        if ! git -C "$REPO_ROOT" submodule update --init --recursive engine >&2; then
            echo "ERROR: git submodule update --init --recursive engine failed. If it says a commit is missing, the engine fork branch this repository points at has not been published yet." >&2
            return 1
        fi
    fi
    if ! od_engine_complete "$ENGINE_DIR"; then
        echo "ERROR: engine/ is still incomplete after the submodule update." >&2
        return 1
    fi
}
