#!/usr/bin/env bash
# Backup-and-recovery drill. Proves the backups can actually be restored.
#
#   ./scripts/recovery_drill.sh            # writes docs/evidence/backup-restore.txt
#
# The drill never touches the live database except to back it up (read-only).
# It works on two scratch databases, queryme_drill and queryme_drill_staging,
# which it creates and drops again. Needs permission to CREATE DATABASE
# (a local PostgreSQL server or the RDS master user).
#
# Scenario 1: catastrophic loss (table dropped, rows wiped) -> full restore.
# Scenario 2: accidental DELETE of old loans while new loans keep arriving
#             -> restore to a staging database and copy back only the lost rows.
set -euo pipefail
cd "$(dirname "$0")/.."
LIVE="${PGDATABASE:-queryme_library}"
DRILL=queryme_drill
STAGING=queryme_drill_staging
OUT="${DRILL_EVIDENCE:-docs/evidence/backup-restore.txt}"
export BACKUP_DIR="${BACKUP_DIR:-backups}"

q()  { psql -X -A -t -v ON_ERROR_STOP=1 "$@"; }
drop_scratch() { for d in $DRILL $STAGING; do psql -X -q -d postgres -c "DROP DATABASE IF EXISTS $d" >/dev/null 2>&1 || true; done; }
trap drop_scratch EXIT
secs() { echo $(( $(date +%s) - $1 )); }

{
echo "QueryMe backup and recovery drill"
echo "Run at:   $(date -u '+%Y-%m-%d %H:%M UTC')"
echo "Source:   $LIVE on ${PGHOST:-local socket} (PostgreSQL $(q -d "$LIVE" -c 'SHOW server_version'))"
echo "Tools:    $(pg_dump --version), $(pg_restore --version)"
drop_scratch

echo
echo "== Step 1. Back up the live database"
./scripts/backup.sh | grep -v '^Removed'
DUMP=$(ls -1t "$BACKUP_DIR/${LIVE}"_*.dump | head -1)
MANIFEST="${DUMP%.dump}.manifest"
LOANS=$(grep '^rows.loan=' "$MANIFEST" | cut -d= -f2)

echo
echo "== Step 2. Restore it into $DRILL (stand-in for production during the drill)"
./scripts/restore.sh "$DUMP" "$DRILL" | tail -1

echo
echo "== Scenario 1: catastrophic loss"
echo "Disaster: TRUNCATE loan, DELETE FROM book, every copy marked lost, view v_overdue_loans dropped"
q -d "$DRILL" -c "TRUNCATE loan; DELETE FROM book; UPDATE copy SET status = 'lost'; DROP VIEW v_overdue_loans;" >/dev/null
echo "State after the disaster:"
./scripts/verify_backup.sh "$MANIFEST" "$DRILL" | grep -E 'MISMATCH|FAILED' || true
echo
echo "Recovery: full restore from $DUMP"
t0=$(date +%s)
./scripts/restore.sh "$DUMP" "$DRILL" | grep -E 'Restored|Verification'
echo "Recovery time (RTO) for a full restore: $(secs "$t0")s"
echo "Data lost (RPO): changes made after the backup at $(grep '^created_utc=' "$MANIFEST" | cut -d= -f2)"

echo
echo "== Scenario 2: accidental DELETE, keep newer work"
NEW_LOAN=$(q -d "$DRILL" -c "
  SELECT checkout_copy(
           (SELECT copy_id FROM copy WHERE status = 'available' ORDER BY copy_id LIMIT 1),
           (SELECT user_id FROM library_user WHERE status = 'active' AND role = 'patron' ORDER BY user_id LIMIT 1),
           CURRENT_DATE + 14)")
echo "After the backup, the desk records new loan $NEW_LOAN (must survive the recovery)."
DELETED=$(q -d "$DRILL" -c "WITH d AS (DELETE FROM loan WHERE checkout_date < CURRENT_DATE - 365 RETURNING 1) SELECT count(*) FROM d")
echo "Disaster: DELETE FROM loan WHERE checkout_date < CURRENT_DATE - 365  -> $DELETED loans deleted by mistake"
echo "Loans now: $(q -d "$DRILL" -c 'SELECT count(*) FROM loan') (backup had $LOANS)"
echo
echo "Recovery: restore the backup into $STAGING, copy back only the deleted rows"
t0=$(date +%s)
./scripts/restore.sh "$DUMP" "$STAGING" | grep -E 'Restored|Verification'
q -d "$STAGING" -c "\copy (SELECT * FROM loan WHERE checkout_date < CURRENT_DATE - 365 ORDER BY loan_id) TO STDOUT" \
  | q -d "$DRILL" -c "\copy loan FROM STDIN"
echo "Rows copied back in $(secs "$t0")s"
RESULT=$(q -d "$DRILL" -c "
  SELECT format('%s|%s|%s',
         (SELECT count(*) FROM loan),
         (SELECT count(*) FROM loan WHERE checkout_date < CURRENT_DATE - 365),
         EXISTS (SELECT 1 FROM loan WHERE loan_id = $NEW_LOAN))")
IFS='|' read -r NOW OLD KEPT <<< "$RESULT"
echo "Loans now: $NOW (= $LOANS from the backup + 1 new loan)"
echo "Old loans recovered: $OLD of $DELETED; new loan $NEW_LOAN still present: $KEPT"
if [[ "$NOW" -eq $((LOANS + 1)) && "$OLD" -eq "$DELETED" && "$KEPT" == "t" ]]; then
  echo "Scenario 2 PASSED"
else
  echo "Scenario 2 FAILED"; exit 1
fi
echo "Integrity after the partial restore:"
q -d "$DRILL" -c "SELECT '  duplicate open loans: ' || count(*) FROM (SELECT copy_id FROM loan WHERE return_date IS NULL GROUP BY copy_id HAVING count(*) > 1) d"
q -d "$DRILL" -c "SELECT '  loans with impossible dates: ' || count(*) FROM loan WHERE due_date < checkout_date OR return_date < checkout_date"

echo
echo "== Cleanup: scratch databases $DRILL and $STAGING dropped. Backup kept at $DUMP"
echo "Drill finished successfully."
} 2>&1 | tee "$OUT"
exit "${PIPESTATUS[0]}"
