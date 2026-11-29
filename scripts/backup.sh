#!/usr/bin/env bash
# Logical backup of the QueryMe database with pg_dump.
#
#   ./scripts/backup.sh
#       -> backups/queryme_library_<UTC time>.dump      (custom format, compressed)
#          backups/queryme_library_<UTC time>.manifest  (row counts, checksums, SHA-256)
#
# Options (environment variables):
#   BACKUP_DIR=backups   where to write the files (backups/ is git-ignored)
#   KEEP=7               how many backups to keep; older ones are deleted
# Connection comes from libpq env vars: PGHOST PGPORT PGUSER PGPASSWORD PGSSLMODE PGSSLROOTCERT.
set -euo pipefail
cd "$(dirname "$0")/.."
DB="${PGDATABASE:-queryme_library}"
DIR="${BACKUP_DIR:-backups}"
KEEP="${KEEP:-7}"
mkdir -p "$DIR"

# pg_dump refuses to dump a server newer than itself, so check first with a clear message.
server_major=$(psql -X -A -t -d "$DB" -c "SELECT current_setting('server_version_num')::int / 10000")
client_major=$(pg_dump --version | grep -oE '[0-9]+' | head -1)
if (( client_major < server_major )); then
  echo "pg_dump $client_major is older than the server (PostgreSQL $server_major)." >&2
  echo "Install postgresql-client-$server_major (or newer) and try again." >&2
  exit 1
fi

stamp=$(date -u +%Y%m%dT%H%M%SZ)
base="$DIR/${DB}_${stamp}"
started=$(date +%s)

# --no-owner/--no-privileges: the dump restores cleanly under any role, on RDS or a laptop.
pg_dump -d "$DB" --format=custom --compress=6 --no-owner --no-privileges -f "$base.dump.partial"
pg_restore --list "$base.dump.partial" > /dev/null        # proves the archive is complete and readable
mv "$base.dump.partial" "$base.dump"

{
  echo "database=$DB"
  echo "host=${PGHOST:-local socket}"
  echo "created_utc=$stamp"
  echo "server_version=$(psql -X -A -t -d "$DB" -c 'SHOW server_version')"
  echo "pg_dump=$(pg_dump --version)"
  echo "sha256=$(sha256sum "$base.dump" | cut -d' ' -f1)"
  psql -X -A -t -v ON_ERROR_STOP=1 -d "$DB" -f sql/backup/fingerprint.sql
} > "$base.manifest"

# Retention: keep the newest $KEEP backups of this database.
ls -1t "$DIR/${DB}"_*.dump 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
  rm -f "$old" "${old%.dump}.manifest"
  echo "Removed old backup $old"
done

echo "Backup written: $base.dump ($(du -h "$base.dump" | cut -f1), $(( $(date +%s) - started ))s)"
echo "Manifest:       $base.manifest"
