#!/usr/bin/env bash
# One-time MariaDB store for the FS13 account service inside the game's own
# Docker database container -- Bash counterpart of auth-db-setup.ps1.
#
#   ./auth-db-setup.sh [--database fs13_auth] [--user fs13_auth] [--password <pw>] [--container aurora-db]
#
# Optional: "STORE mariadb" with no DB_* lines already uses the game's own
# database from config/dbconfig.txt. This creates a schema of its own instead,
# plus a user with rights on it only, through the container's root login from
# docker-compose.yml, and prints the DB_* lines to add to authconfig.txt.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DATABASE=fs13_auth
USER_NAME=fs13_auth
PASSWORD=""
CONTAINER=aurora-db
while [ $# -gt 0 ]; do
    case "$1" in
        --database) shift; DATABASE="${1:-}" ;;
        --user) shift; USER_NAME="${1:-}" ;;
        --password) shift; PASSWORD="${1:-}" ;;
        --container) shift; CONTAINER="${1:-}" ;;
        *) echo "unknown option: $1"; exit 2 ;;
    esac
    shift
done

for name in "$DATABASE" "$USER_NAME"; do
    if ! [[ "$name" =~ ^[A-Za-z0-9_]+$ ]]; then
        echo "Names may only contain letters, digits and underscores: $name"
        exit 2
    fi
done
if [ -z "$PASSWORD" ]; then
    PASSWORD="$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
fi
case "$PASSWORD" in
    *\'*|*\\*) echo "The password may not contain quotes or backslashes."; exit 2 ;;
esac

# Root password and published port, from the same files docker compose reads.
ROOT_PASSWORD="$(awk -v c="$CONTAINER" '
    /container_name:/ { in_db = ($2 == c) }
    in_db && /MARIADB_ROOT_PASSWORD:/ { print $2; exit }
' "$REPO_ROOT/docker-compose.yml")"
ROOT_PASSWORD="${ROOT_PASSWORD:-aurora_root}"
DB_PORT=3306
if [ -f "$REPO_ROOT/.env" ]; then
    port_line="$(grep -E '^[[:space:]]*DB_PORT[[:space:]]*=' "$REPO_ROOT/.env" | tail -1)"
    [ -n "$port_line" ] && DB_PORT="${port_line#*=}"
fi

SQL="CREATE DATABASE IF NOT EXISTS \`$DATABASE\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$USER_NAME'@'%' IDENTIFIED BY '$PASSWORD';
ALTER USER '$USER_NAME'@'%' IDENTIFIED BY '$PASSWORD';
GRANT ALL PRIVILEGES ON \`$DATABASE\`.* TO '$USER_NAME'@'%';
FLUSH PRIVILEGES;"

echo ">>> creating schema $DATABASE and user $USER_NAME in container $CONTAINER"
if ! printf '%s\n' "$SQL" | docker exec -i "$CONTAINER" mariadb -uroot "-p$ROOT_PASSWORD"; then
    echo "mariadb in container $CONTAINER failed. Is the database running (scripts/db_start.sh)?"
    exit 1
fi

# The credentials go into a dbconfig.txt-style file that .gitignore keeps out of git,
# never into config/authconfig.txt (which is tracked).
CREDENTIALS="$REPO_ROOT/config/auth_dbconfig.txt"
cat > "$CREDENTIALS" <<EOF
# FS13 account service: its own MariaDB schema (written by scripts/opendream/auth-db-setup.sh). Not tracked by git.
ADDRESS 127.0.0.1
PORT $DB_PORT
DATABASE $DATABASE
LOGIN $USER_NAME
PASSWORD $PASSWORD
EOF

cat <<EOF

Done. Credentials written to $CREDENTIALS (gitignored).
Put these two lines in config/authconfig.txt (replacing the STORE sqlite line) and restart auth-server.sh:

STORE mariadb
DB_CONFIG config/auth_dbconfig.txt

The service creates its tables on first start. Accounts already in the SQLite store are not moved.
EOF
