#!/usr/bin/env bash
# Run the QueryMe test suite and record the results.
#   ./scripts/run_tests.sh                 # writes docs/evidence/test-results.txt
#   ./scripts/run_tests.sh --no-evidence   # just print
# Connection comes from libpq env vars (PGHOST PGPORT PGUSER PGPASSWORD PGSSLMODE ...).
# The SQL tests run inside BEGIN ... ROLLBACK and leave no data behind; the
# concurrency test creates three rows and deletes them again.
set -uo pipefail
cd "$(dirname "$0")/.."
DB="${PGDATABASE:-queryme_library}"
OUT=docs/evidence/test-results.txt
[[ "${1:-}" == "--no-evidence" ]] && OUT=/dev/null

raw=$(mktemp)
{
  for f in sql/tests/[0-9]*.sql; do
    echo "SECTION|$f"
    psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -o /dev/null -f "$f" 2>&1 \
      | sed -nE 's/.*NOTICE:  ((PASS|FAIL)\|.*)$/\1/p; s/^.*(ERROR: .*)$/ERROR|\1/p'
  done
  echo "SECTION|scripts/test_concurrency.sh"
  ./scripts/test_concurrency.sh
} > "$raw" 2>&1

pass=$(grep -c '^PASS|' "$raw"); failc=$(grep -c '^FAIL|' "$raw"); errc=$(grep -c '^ERROR' "$raw")
server=$(psql -X -A -t -d "$DB" -c "SHOW server_version" 2>/dev/null)
{
  echo "QueryMe test suite"
  echo "Run at:   $(date -u '+%Y-%m-%d %H:%M UTC')"
  echo "Database: $DB on ${PGHOST:-local socket} (PostgreSQL $server)"
  echo
  awk -F'|' '
    /^SECTION\|/ { printf "\n%s\n", $2; next }
    /^ERROR/     { sub(/^ERROR\|/, ""); printf "  ERROR       %s\n", $0; next }
    { printf "  %-4s  %-4s  %s%s\n", $1, $2, $3, ($4 != "" ? "  <-- " $4 : "") }' "$raw"
  echo
  echo "Summary: $pass passed, $failc failed, $errc errors"
} | tee "$OUT"
rm -f "$raw"
[[ $failc -eq 0 && $errc -eq 0 ]]
