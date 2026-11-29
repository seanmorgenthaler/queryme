#!/usr/bin/env bash
# Restore a pg_dump backup into a database, then verify it against the manifest.
#
#   ./scripts/restore.sh backups/queryme_library_<time>.dump                  # -> queryme_library_restore
#   ./scripts/restore.sh backups/queryme_library_<time>.dump my_target_db
#   FORCE=yes ./scripts/restore.sh <dump> queryme_library                     # overwrite the live database
#
# Restoring to a separate database first is the safe default: check it, then
# switch the application over or copy back only the rows you need.
set -euo pipefail
cd "$(dirname "$0")/.."
DUMP="${1:?usage: restore.sh <file.dump> [target_database]}"
TARGET="${2:-queryme_library_restore}"
LIVE="${PGDATABASE:-queryme_library}"
MANIFEST="${DUMP%.dump}.manifest"
JOBS="${JOBS:-4}"

[[ -f "$DUMP" ]] || { echo "No such backup: $DUMP" >&2; exit 1; }
if [[ "$TARGET" == "$LIVE" && "${FORCE:-}" != "yes" ]]; then
  echo "Refusing to overwrite the live database '$LIVE'. Re-run with FORCE=yes if that is really intended." >&2
  exit 1
fi

# 1. Integrity of the file itself.
if [[ -f "$MANIFEST" ]]; then
  want=$(grep '^sha256=' "$MANIFEST" | cut -d= -f2)
  have=$(sha256sum "$DUMP" | cut -d' ' -f1)
  [[ "$want" == "$have" ]] || { echo "Checksum mismatch: $DUMP is corrupted or was modified." >&2; exit 1; }
  echo "Checksum OK ($have)"
fi

started=$(date +%s)
# 2. Create the target database if it does not exist.
exists=$(psql -X -A -t -d postgres -c "SELECT 1 FROM pg_database WHERE datname = '$TARGET'")
if [[ -z "$exists" ]]; then
  psql -X -q -d postgres -c "CREATE DATABASE \"$TARGET\""
  echo "Created database $TARGET"
fi

# 3. Restore. --clean --if-exists replaces existing objects, so re-running is safe.
pg_restore -d "$TARGET" --clean --if-exists --no-owner --no-privileges --exit-on-error --jobs="$JOBS" "$DUMP"
psql -X -q -d "$TARGET" -c "ANALYZE"
echo "Restored $DUMP into $TARGET in $(( $(date +%s) - started ))s"

# 4. Prove the restored data is identical to what was backed up.
if [[ -f "$MANIFEST" ]]; then
  ./scripts/verify_backup.sh "$MANIFEST" "$TARGET"
else
  echo "No manifest next to the dump, so the restore was not verified."
fi
