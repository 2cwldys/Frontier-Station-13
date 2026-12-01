#!/usr/bin/env bash
# Makes or refreshes the copy of the live database the OpenDream test server uses (the bash counterpart of
# opendream-db-copy.ps1): the live database (config/dbconfig.txt) copied into aurora_persist_od in the same
# MariaDB container, in one transaction, and the game's database user given access. The copy is replaced as a
# whole. Passwords stay inside the container.
#   ./opendream-db-copy.sh [--target NAME] [--yes]
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TARGET="aurora_persist_od"
YES=0
while [ $# -gt 0 ]; do
    case "$1" in
        --target) TARGET="${2:-}"; shift 2 ;;
        --yes) YES=1; shift ;;
        *) echo "unknown option $1"; exit 2 ;;
    esac
done
SOURCE="$(sed -n 's/^[[:space:]]*DATABASE[[:space:]][[:space:]]*\([^[:space:]]*\).*/\1/p' "$REPO_ROOT/config/dbconfig.txt" 2>/dev/null | tail -n 1)"
SOURCE="${SOURCE:-aurora_persist}"
case "$TARGET" in ''|*[!A-Za-z0-9_]*) echo "ERROR: the copy needs a plain name."; exit 2 ;; esac
[ "$TARGET" = "$SOURCE" ] && { echo "ERROR: the copy cannot be the live database ($SOURCE)."; exit 2; }
docker info >/dev/null 2>&1 || { echo "ERROR: Docker is not running."; exit 1; }
if [ -f "$REPO_ROOT/data/opendream-server.pid" ] && kill -0 "$(cat "$REPO_ROOT/data/opendream-server.pid")" 2>/dev/null; then
    echo "ERROR: an OpenDream game server of this folder is running; stop it first (opendream-stop-all.sh)."
    exit 1
fi
EXISTS="$(docker exec aurora-db sh -c "mariadb -uroot -p\"\$MARIADB_ROOT_PASSWORD\" -N -e \"SHOW DATABASES LIKE '$TARGET'\"" 2>/dev/null)"
if [ -n "$EXISTS" ] && [ "$YES" -eq 0 ]; then
    read -r -p "Replace the copy $TARGET with a fresh copy of $SOURCE? Everything saved in the copy is lost. (y/N) " ANSWER
    [ "$ANSWER" = "y" ] || [ "$ANSWER" = "Y" ] || exit 1
fi
echo ">>> Copying $SOURCE into $TARGET"
docker exec aurora-db sh -c "set -e; P=\"\$MARIADB_ROOT_PASSWORD\"; mariadb -uroot -p\"\$P\" -e \"DROP DATABASE IF EXISTS $TARGET; CREATE DATABASE $TARGET CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci; GRANT ALL PRIVILEGES ON $TARGET.* TO aurora@'%'; FLUSH PRIVILEGES;\"; mariadb-dump -uroot -p\"\$P\" --single-transaction --routines --triggers --events $SOURCE | mariadb -uroot -p\"\$P\" $TARGET" 2>&1 | grep -v -i warning
echo "Done: $TARGET is a copy of $SOURCE."
