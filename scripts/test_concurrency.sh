#!/usr/bin/env bash
# Two circulation desks race for the same copy at the same time.
# Uses two real psql sessions, so it needs committed fixture rows; they are
# created with unique names and removed again on exit (even after a failure).
# Output lines use the same PASS|id|description format as the SQL tests.
set -uo pipefail
cd "$(dirname "$0")/.."
DB="${PGDATABASE:-queryme_library}"
q() { psql -X -q -A -t -v ON_ERROR_STOP=1 -d "$DB" "$@"; }
pass() { echo "PASS|$1|$2"; }
fail() { echo "FAIL|$1|$2|$3"; }
TAG="conc-$(date +%s)-$$"

read -r COPY USER_A USER_B < <(q <<SQL
WITH c AS (INSERT INTO copy (item_id) SELECT item_id FROM item ORDER BY item_id LIMIT 1 RETURNING copy_id),
     a AS (INSERT INTO library_user (name, email) VALUES ('Desk A patron', '$TAG-a@queryme.example') RETURNING user_id),
     b AS (INSERT INTO library_user (name, email) VALUES ('Desk B patron', '$TAG-b@queryme.example') RETURNING user_id)
SELECT (SELECT copy_id FROM c) || ' ' || (SELECT user_id FROM a) || ' ' || (SELECT user_id FROM b);
SQL
)
if [[ -z "${COPY:-}" ]]; then echo "ERROR: could not create the concurrency fixture"; exit 1; fi
cleanup() {
  q -c "DELETE FROM loan WHERE copy_id = $COPY; DELETE FROM copy WHERE copy_id = $COPY;
        DELETE FROM library_user WHERE user_id IN ($USER_A, $USER_B);" >/dev/null 2>&1
}
trap cleanup EXIT

# ---------- Race 1: desk B waits for desk A's lock, then is refused ----------
# Desk A checks the copy out and keeps its transaction open for 3 seconds.
q -c "BEGIN; SELECT checkout_copy($COPY, $USER_A, CURRENT_DATE + 14); SELECT pg_sleep(3); COMMIT;" >/dev/null 2>&1 &
A_PID=$!
sleep 1
# Desk B tries the same copy while A is still open.
start=$(date +%s.%N)
B_OUT=$(q -c "SET lock_timeout = '15s'; BEGIN; SELECT checkout_copy($COPY, $USER_B, CURRENT_DATE + 14); COMMIT;" 2>&1)
B_RC=$?
waited=$(awk -v s="$start" -v e="$(date +%s.%N)" 'BEGIN { printf "%.1f", e - s }')
wait $A_PID; A_RC=$?

[[ $A_RC -eq 0 ]] && pass T72 "race: desk A's checkout commits" || fail T72 "race: desk A's checkout commits" "psql exit $A_RC"
if awk -v w="$waited" 'BEGIN { exit !(w >= 1.5) }'; then
  pass T73 "race: desk B blocks on A's row lock instead of reading stale data (waited ${waited}s)"
else
  fail T73 "race: desk B blocks on A's row lock" "B returned after ${waited}s"
fi
if [[ $B_RC -ne 0 && "$B_OUT" == *"unavailable"* ]]; then
  pass T74 "race: after A commits, desk B is refused (copy is no longer available)"
else
  fail T74 "race: after A commits, desk B is refused" "exit $B_RC: $(echo "$B_OUT" | tr '\n' ' ')"
fi
OPEN=$(q -c "SELECT count(*) || ':' || coalesce(min(user_id), 0) FROM loan WHERE copy_id = $COPY AND return_date IS NULL")
[[ "$OPEN" == "1:$USER_A" ]] && pass T75 "race: exactly one open loan exists, owned by desk A" \
                            || fail T75 "race: exactly one open loan, owned by desk A" "got count:user = $OPEN"

# ---------- Race 2: a desk that must not wait gives up quickly ----------
q -c "UPDATE loan SET return_date = CURRENT_DATE WHERE copy_id = $COPY AND return_date IS NULL;
      UPDATE copy SET status = 'available' WHERE copy_id = $COPY;" >/dev/null
q -c "BEGIN; SELECT checkout_copy($COPY, $USER_A, CURRENT_DATE + 14); SELECT pg_sleep(3); ROLLBACK;" >/dev/null 2>&1 &
A_PID=$!
sleep 1
B_OUT=$(q -c "SET lock_timeout = '500ms'; SELECT checkout_copy($COPY, $USER_B, CURRENT_DATE + 14);" 2>&1)
B_RC=$?
wait $A_PID
if [[ $B_RC -ne 0 && "$B_OUT" == *"lock timeout"* ]]; then
  pass T76 "lock_timeout: desk B gives up after 500 ms while A holds the copy (SQLSTATE 55P03)"
else
  fail T76 "lock_timeout: desk B gives up after 500 ms" "exit $B_RC: $(echo "$B_OUT" | tr '\n' ' ')"
fi
STATE=$(q -c "SELECT status FROM copy WHERE copy_id = $COPY")
[[ "$STATE" == "available" ]] && pass T77 "rollback: after A rolls back, the copy is available again" \
                              || fail T77 "rollback: after A rolls back, the copy is available again" "status = $STATE"
