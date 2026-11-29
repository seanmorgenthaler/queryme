-- =====================================================================
-- 05_transactions.sql  --  checkout_copy() and transaction behaviour
-- in a single session (the two-session race is in scripts/test_concurrency.sh).
-- =====================================================================
BEGIN;
\ir _helpers.sql

-- Fixture: one item with two fresh copies, one active and one suspended patron.
CREATE TEMP TABLE fx AS
WITH it AS (
    SELECT item_id FROM item WHERE media_type = 'book' ORDER BY item_id LIMIT 1
), c1 AS (
    INSERT INTO copy (item_id) SELECT item_id FROM it RETURNING copy_id
), c2 AS (
    INSERT INTO copy (item_id) SELECT item_id FROM it RETURNING copy_id
), ua AS (
    INSERT INTO library_user (name, email) VALUES ('Txn Active', 'txn.active@queryme.example') RETURNING user_id
), us AS (
    INSERT INTO library_user (name, email, status) VALUES ('Txn Suspended', 'txn.suspended@queryme.example', 'suspended')
    RETURNING user_id
)
SELECT (SELECT copy_id FROM c1) AS copy1, (SELECT copy_id FROM c2) AS copy2,
       (SELECT user_id FROM ua) AS active_user, (SELECT user_id FROM us) AS suspended_user;

-- Rejections first: each runs in a subtransaction, so a failure must leave no trace.
SELECT pg_temp.expect_error('T56', 'checkout by a suspended patron is refused',
    format('SELECT checkout_copy(%s, %s, CURRENT_DATE + 14)', copy1, suspended_user), 'P0001') FROM fx;
SELECT pg_temp.expect_error('T57', 'checkout of a non-existent copy is refused',
    format('SELECT checkout_copy(-1, %s, CURRENT_DATE + 14)', active_user), 'P0001') FROM fx;
SELECT pg_temp.expect_error('T58', 'checkout with a due date in the past is refused',
    format('SELECT checkout_copy(%s, %s, CURRENT_DATE - 1)', copy1, active_user), '23514') FROM fx;
SELECT pg_temp.eq('T59', 'ATOMICITY: after the failed checkout the copy is still available with no open loan',
    (SELECT c.status || '/' || count(l.loan_id) FROM copy c
     LEFT JOIN loan l ON l.copy_id = c.copy_id AND l.return_date IS NULL
     WHERE c.copy_id = (SELECT copy1 FROM fx) GROUP BY c.status)::text, 'available/0'::text);

-- Successful checkout.
CREATE TEMP TABLE got AS
SELECT checkout_copy(copy1, active_user, CURRENT_DATE + 14) AS loan_id FROM fx;
SELECT pg_temp.ok('T60', 'checkout of an available copy returns a new loan id',
    (SELECT loan_id FROM got) IS NOT NULL);
SELECT pg_temp.eq('T61', 'checkout marks the copy checked_out and records exactly one open loan',
    (SELECT c.status || '/' || count(l.loan_id) FROM copy c
     LEFT JOIN loan l ON l.copy_id = c.copy_id AND l.return_date IS NULL
     WHERE c.copy_id = (SELECT copy1 FROM fx) GROUP BY c.status)::text, 'checked_out/1'::text);
SELECT pg_temp.eq('T62', 'loan row carries the patron, today''s date and the requested due date',
    (SELECT format('%s,%s,%s', user_id = (SELECT active_user FROM fx), checkout_date = CURRENT_DATE,
                   due_date = CURRENT_DATE + 14) FROM loan WHERE loan_id = (SELECT loan_id FROM got)),
    't,t,t'::text);
SELECT pg_temp.expect_error('T63', 'checking out the same copy again is refused',
    format('SELECT checkout_copy(%s, %s, CURRENT_DATE + 14)', copy1, active_user), 'P0001') FROM fx;

-- Savepoints: undo part of a transaction without losing the rest.
SAVEPOINT before_second;
SELECT checkout_copy(copy2, active_user, CURRENT_DATE + 7) FROM fx;
ROLLBACK TO SAVEPOINT before_second;
SELECT pg_temp.ok('T64', 'ROLLBACK TO SAVEPOINT undoes the second checkout but keeps the first',
    (SELECT status FROM copy WHERE copy_id = (SELECT copy2 FROM fx)) = 'available'
    AND (SELECT status FROM copy WHERE copy_id = (SELECT copy1 FROM fx)) = 'checked_out');

-- Return (check-in) as one unit of work.
UPDATE loan SET return_date = CURRENT_DATE WHERE loan_id = (SELECT loan_id FROM got);
UPDATE copy SET status = 'available' WHERE copy_id = (SELECT copy1 FROM fx);
SELECT pg_temp.lives_ok('T65', 'after check-in the same copy can be borrowed again',
    format('SELECT checkout_copy(%s, %s, CURRENT_DATE + 14)', copy1, active_user)) FROM fx;

ROLLBACK;
