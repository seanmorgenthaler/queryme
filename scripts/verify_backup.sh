#!/usr/bin/env bash
# Compare a database with the fingerprint stored in a backup manifest.
#   ./scripts/verify_backup.sh backups/queryme_library_<time>.manifest [database]
# The database defaults to queryme_library_restore. Exits 1 if anything differs.
set -euo pipefail
cd "$(dirname "$0")/.."
MANIFEST="${1:?usage: verify_backup.sh <manifest> [database]}"
TARGET="${2:-queryme_library_restore}"

expected=$(grep -E '^(rows|md5|seq|objects)\.' "$MANIFEST")
if ! actual=$(psql -X -A -t -v ON_ERROR_STOP=1 -d "$TARGET" -f sql/backup/fingerprint.sql 2>&1); then
  echo "  MISMATCH  $TARGET could not be fingerprinted: $(grep -m1 'ERROR' <<< "$actual" | sed 's/.*ERROR: *//')"
  echo "Verification FAILED: $TARGET differs from the backup."
  exit 1
fi

bad=0
while IFS= read -r line; do
  key=${line%%=*}
  want=${line#*=}
  got=$(grep -E "^${key//./\\.}=" <<< "$actual" | head -1 | cut -d= -f2- || true)
  if [[ "$got" == "$want" ]]; then
    printf '  MATCH     %-22s %s\n' "$key" "${want:0:40}"
  else
    printf '  MISMATCH  %-22s expected %s, found %s\n' "$key" "${want:0:40}" "${got:-<missing>}"
    bad=1
  fi
done <<< "$expected"

if (( bad )); then
  echo "Verification FAILED: $TARGET differs from the backup."
  exit 1
fi
echo "Verification passed: $TARGET matches the backup exactly ($(grep -c . <<< "$expected") checks)."
