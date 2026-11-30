#!/bin/sh
# Installs the system libraries the Frontier Station 13 client needs on Linux.
#
# The client package carries the game engine, its own .NET runtime and its
# embedded browser (CEF). The libraries below come from the Linux distribution
# instead: graphics, sound, fonts, accessibility and the GTK toolkit, which every
# distribution builds for itself. Desktop systems usually have all of them;
# minimal installs (servers, WSL, containers) often lack NSS, ALSA and fonts.
#
#   ./install-dependencies.sh           install whatever is missing; the package
#                                       manager shows its list and asks first
#   ./install-dependencies.sh --check   only report: exit 0 when nothing is
#                                       missing, 1 when something is, 2 when this
#                                       system cannot be checked
#
# Package managers: apt (Debian, Ubuntu, Mint, Pop!_OS), dnf (Fedora), zypper
# (openSUSE), pacman (Arch, Manjaro). Elsewhere, install what --check names with
# your own package manager.
#
# In the repository this is scripts/opendream/install-client-dependencies.sh.
# make-client-package copies it into the Linux package as install-dependencies.sh
# and warns when a library the client's binaries link against is missing from
# the table below.

set -u
set -f

# library | apt package | pacman package
# dnf and zypper install a library by its own name ("<library>()(64bit)").
# Linked by the client's binaries (libcef.so, libswnfd.so, libfluidsynth.so.3,
# libGLESv2.so): everything from libnss3 to libz. Loaded at run time: libX11-xcb,
# libXcursor, libXi (windowing), libGL/libEGL (rendering), libfreetype (text),
# libssl (HTTPS for sign-in and the client), libpulse (sound through PulseAudio or
# PipeWire; without it OpenAL only tries ALSA's default device).
LIBRARIES='
libnss3.so|libnss3|nss
libnssutil3.so|libnss3|nss
libsmime3.so|libnss3|nss
libnspr4.so|libnspr4|nspr
libasound.so.2|libasound2|alsa-lib
libatk-1.0.so.0|libatk1.0-0|at-spi2-core
libatk-bridge-2.0.so.0|libatk-bridge2.0-0|at-spi2-core
libatspi.so.0|libatspi2.0-0|at-spi2-core
libcups.so.2|libcups2|libcups
libdbus-1.so.3|libdbus-1-3|dbus
libexpat.so.1|libexpat1|expat
libgbm.so.1|libgbm1|mesa
libdrm.so.2|libdrm2|libdrm
libudev.so.1|libudev1|systemd-libs
libz.so.1|zlib1g|zlib
libglib-2.0.so.0|libglib2.0-0|glib2
libgobject-2.0.so.0|libglib2.0-0|glib2
libgio-2.0.so.0|libglib2.0-0|glib2
libgtk-3.so.0|libgtk-3-0|gtk3
libgdk-3.so.0|libgtk-3-0|gtk3
libgdk_pixbuf-2.0.so.0|libgdk-pixbuf-2.0-0|gdk-pixbuf2
libpango-1.0.so.0|libpango-1.0-0|pango
libpangocairo-1.0.so.0|libpangocairo-1.0-0|pango
libcairo.so.2|libcairo2|cairo
libcairo-gobject.so.2|libcairo-gobject2|cairo
libX11.so.6|libx11-6|libx11
libX11-xcb.so.1|libx11-xcb1|libx11
libxcb.so.1|libxcb1|libxcb
libXcomposite.so.1|libxcomposite1|libxcomposite
libXdamage.so.1|libxdamage1|libxdamage
libXext.so.6|libxext6|libxext
libXfixes.so.3|libxfixes3|libxfixes
libXrandr.so.2|libxrandr2|libxrandr
libXcursor.so.1|libxcursor1|libxcursor
libXi.so.6|libxi6|libxi
libxkbcommon.so.0|libxkbcommon0|libxkbcommon
libGL.so.1|libgl1|libglvnd
libEGL.so.1|libegl1|libglvnd
libfreetype.so.6|libfreetype6|freetype2
libssl.so.3|libssl3|openssl
libpulse.so.0|libpulse0|libpulse
'
# Not in the table: ICU (Unicode support for the client's .NET runtime), whose
# library name carries its version (libicuuc.so.74 and so on), and fonts, which
# the embedded browser needs to draw any text. Both are checked below.

MODE=install
case "${1:-}" in
    --check) MODE=check ;;
    '') ;;
    *) echo "usage: $0 [--check]"; exit 2 ;;
esac

LDCONFIG=''
for candidate in ldconfig /sbin/ldconfig /usr/sbin/ldconfig /usr/bin/ldconfig; do
    if command -v "$candidate" >/dev/null 2>&1; then LDCONFIG=$candidate; break; fi
done
if [ -z "$LDCONFIG" ]; then
    echo "Cannot check the system libraries here: ldconfig was not found."
    exit 2
fi

# The system's library list, read once per check (find_missing).
LIBRARY_CACHE=''

has_library() {
    printf '%s\n' "$LIBRARY_CACHE" | awk -v lib="$1" '$1 == lib && /x86-64/ { found = 1 } END { exit !found }'
}

has_icu() {
    printf '%s\n' "$LIBRARY_CACHE" | awk '$1 ~ /^libicuuc\.so\.[0-9]+$/ && /x86-64/ { found = 1 } END { exit !found }'
}

has_fonts() {
    for dir in /usr/share/fonts /usr/local/share/fonts "${HOME:-/nonexistent}/.local/share/fonts" "${HOME:-/nonexistent}/.fonts"; do
        if [ -d "$dir" ] && find "$dir" -type f \( -name '*.ttf' -o -name '*.otf' -o -name '*.ttc' -o -name '*.pfb' \) 2>/dev/null | head -n 1 | grep -q .; then
            return 0
        fi
    done
    return 1
}

add_word() {   # add_word <list> <word>: the list with the word added once
    case " $1 " in
        *" $2 "*) printf '%s' "$1" ;;
        *) printf '%s' "${1:+$1 }$2" ;;
    esac
}

# Debian 13 and Ubuntu 24.04 renamed many libraries with a t64 suffix (libasound2 became
# libasound2t64); the old name is then a virtual package that apt will not choose by itself.
apt_package() {
    for name in "${1}t64" "$1"; do
        if apt-cache policy "$name" 2>/dev/null | grep -q 'Candidate: [^(]'; then
            printf '%s' "$name"
            return
        fi
    done
    printf '%s' "$1"
}

find_missing() {
    LIBRARY_CACHE=$("$LDCONFIG" -p 2>/dev/null)
    MISSING_LIBRARIES=''
    MISSING_APT=''
    MISSING_PACMAN=''
    MISSING_RPM=''
    NEED_ICU=0
    NEED_FONTS=0
    old_ifs=$IFS
    IFS='
'
    for entry in $LIBRARIES; do
        lib=${entry%%|*}
        rest=${entry#*|}
        apt=${rest%%|*}
        pacman=${rest#*|}
        if has_library "$lib"; then continue; fi
        if [ "$lib" = libssl.so.3 ] && has_library libssl.so.1.1; then continue; fi
        MISSING_LIBRARIES=$(add_word "$MISSING_LIBRARIES" "$lib")
        MISSING_APT=$(add_word "$MISSING_APT" "$apt")
        MISSING_PACMAN=$(add_word "$MISSING_PACMAN" "$pacman")
        MISSING_RPM=$(add_word "$MISSING_RPM" "$lib()(64bit)")
    done
    IFS=$old_ifs
    if ! has_icu; then NEED_ICU=1; MISSING_LIBRARIES=$(add_word "$MISSING_LIBRARIES" 'libicuuc.so.*(ICU)'); fi
    if ! has_fonts; then NEED_FONTS=1; MISSING_LIBRARIES=$(add_word "$MISSING_LIBRARIES" 'fonts'); fi
}

find_missing
if [ -z "$MISSING_LIBRARIES" ]; then
    [ "$MODE" = check ] || echo "Every system library the Frontier Station 13 client needs is installed."
    exit 0
fi
echo "Missing system libraries the game needs: $MISSING_LIBRARIES"
[ "$MODE" = check ] && exit 1

SUDO=''
if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO=sudo
    else
        echo "Installing needs root: run this script as root, or install the libraries above with your package manager."
        exit 1
    fi
fi

if command -v apt-get >/dev/null 2>&1; then
    echo ">>> apt-get update"
    $SUDO apt-get update || exit 1
    packages=''
    for package in $MISSING_APT; do
        packages=$(add_word "$packages" "$(apt_package "$package")")
    done
    if [ "$NEED_ICU" = 1 ]; then
        icu=$(apt-cache pkgnames libicu 2>/dev/null | grep -E '^libicu[0-9]+$' | sort -V | tail -n 1)
        [ -n "$icu" ] && packages=$(add_word "$packages" "$icu")
    fi
    [ "$NEED_FONTS" = 1 ] && packages=$(add_word "$packages" fonts-dejavu-core)
    echo ">>> apt-get install $packages"
    $SUDO apt-get install $packages || exit 1
elif command -v dnf >/dev/null 2>&1; then
    packages=$MISSING_RPM
    [ "$NEED_ICU" = 1 ] && packages=$(add_word "$packages" libicu)
    [ "$NEED_FONTS" = 1 ] && packages=$(add_word "$packages" dejavu-sans-fonts)
    echo ">>> dnf install $packages"
    $SUDO dnf install $packages || exit 1
elif command -v zypper >/dev/null 2>&1; then
    packages=$MISSING_RPM
    [ "$NEED_ICU" = 1 ] && packages=$(add_word "$packages" icu)
    [ "$NEED_FONTS" = 1 ] && packages=$(add_word "$packages" dejavu-fonts)
    echo ">>> zypper install $packages"
    $SUDO zypper install $packages || exit 1
elif command -v pacman >/dev/null 2>&1; then
    packages=$MISSING_PACMAN
    [ "$NEED_ICU" = 1 ] && packages=$(add_word "$packages" icu)
    [ "$NEED_FONTS" = 1 ] && packages=$(add_word "$packages" ttf-dejavu)
    echo ">>> pacman -S --needed $packages"
    $SUDO pacman -S --needed $packages || exit 1
else
    echo "No supported package manager (apt, dnf, zypper, pacman) was found: install the libraries above with yours."
    exit 1
fi

find_missing
if [ -n "$MISSING_LIBRARIES" ]; then
    echo "Still missing after the install: $MISSING_LIBRARIES"
    exit 1
fi
echo "Every system library the Frontier Station 13 client needs is installed."
exit 0
