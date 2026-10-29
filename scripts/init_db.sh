#!/usr/bin/env bash
# Create the local PostgreSQL role, the app + test databases and the pgvector
# extension, using the POSTGRES_* values from .env. Safe to run repeatedly.
#
# Needs PostgreSQL + pgvector installed and running, e.g. on Fedora:
#   sudo dnf install postgresql-server postgresql-contrib pgvector
#   sudo postgresql-setup --initdb && sudo systemctl enable --now postgresql
set -euo pipefail
cd "$(dirname "$0")/.."

get() { grep -E "^$1=" .env 2>/dev/null | head -n1 | cut -d= -f2- || true; }
DB_USER="$(get POSTGRES_USER)";     DB_USER="${DB_USER:-postgres}"
DB_PASS="$(get POSTGRES_PASSWORD)"; DB_PASS="${DB_PASS:-postgres}"
DB_NAME="$(get POSTGRES_DB)";       DB_NAME="${DB_NAME:-finsight}"

command -v psql >/dev/null 2>&1 || { echo "error: psql not found - install PostgreSQL first." >&2; exit 1; }

if   [[ "$(id -u)" -eq 0 ]];       then ADMIN=(runuser -u postgres -- psql)
elif [[ "$(id -un)" == postgres ]]; then ADMIN=(psql)
else                                     ADMIN=(sudo -u postgres psql); fi

echo "==> Creating role '$DB_USER', databases '$DB_NAME' + '${DB_NAME}_test', extension 'vector'"
(cd / && "${ADMIN[@]}" -X -q -v ON_ERROR_STOP=1 -v u="$DB_USER" -v pw="$DB_PASS" -v db="$DB_NAME" -v tdb="${DB_NAME}_test" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'u', :'pw')
 WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'u')\gexec
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'u', :'pw')\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'u')
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db')\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'tdb', :'u')
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'tdb')\gexec
\connect :"db"
CREATE EXTENSION IF NOT EXISTS vector;
\connect :"tdb"
CREATE EXTENSION IF NOT EXISTS vector;
SQL
)

if PGPASSWORD="$DB_PASS" psql -X -q -h 127.0.0.1 -U "$DB_USER" -d "$DB_NAME" -c 'SELECT 1' >/dev/null 2>&1; then
  echo "==> OK: $DB_USER@127.0.0.1/$DB_NAME accepts password logins."
else
  cat >&2 <<MSG
warn: databases exist, but a password login over TCP failed. On Fedora the default
      pg_hba.conf uses 'ident' for 127.0.0.1 / ::1. Switch it to scram-sha-256:

  sudo sed -i -E 's/^(host[[:space:]]+all[[:space:]]+all[[:space:]]+(127\.0\.0\.1\/32|::1\/128)[[:space:]]+)ident/\1scram-sha-256/' /var/lib/pgsql/data/pg_hba.conf
  sudo systemctl restart postgresql
MSG
  exit 1
fi
