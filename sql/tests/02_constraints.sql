-- =====================================================================
-- 02_constraints.sql  --  Does the schema reject invalid data?
-- Each statement below must FAIL with the listed SQLSTATE:
--   23502 not_null_violation   23503 foreign_key_violation
--   23505 unique_violation     23514 check_violation
-- Everything runs in subtransactions inside BEGIN ... ROLLBACK.
-- =====================================================================
BEGIN;
\ir _helpers.sql

-- Fixture: one book item, one copy of it, one active patron (all rolled back at the end).
CREATE TEMP TABLE fx AS
WITH i AS (
    INSERT INTO item (title, media_type, publishing_date, dewey_decimal_id)
    VALUES ('QA fixture book', 'book', DATE '2020-01-01', '005.74') RETURNING item_id
), b AS (
    INSERT INTO book (item_id, author, isbn) SELECT item_id, 'QA, Tester', '9780000000002' FROM i
), c AS (
    INSERT INTO copy (item_id) SELECT item_id FROM i RETURNING copy_id
), u AS (
    INSERT INTO library_user (name, email) VALUES ('QA Patron', 'qa.patron@queryme.example') RETURNING user_id
)
SELECT (SELECT item_id FROM i) AS item_id, (SELECT copy_id FROM c) AS copy_id, (SELECT user_id FROM u) AS user_id,
       (SELECT item_id FROM item WHERE media_type = 'video' ORDER BY item_id LIMIT 1) AS video_item_id;

SELECT pg_temp.expect_error('T18', 'item with an unknown media_type is rejected',
    $$INSERT INTO item (title, media_type) VALUES ('Bad', 'hologram')$$, '23514');

SELECT pg_temp.expect_error('T19', 'item with a malformed Dewey number is rejected',
    $$INSERT INTO item (title, media_type, dewey_decimal_id) VALUES ('Bad', 'book', 'ABC')$$, '23514');

SELECT pg_temp.expect_error('T20', 'item without a title is rejected',
    $$INSERT INTO item (title, media_type) VALUES (NULL, 'book')$$, '23502');

SELECT pg_temp.expect_error('T21', 'book subtype row for a video item is rejected',
    format($$INSERT INTO book (item_id, author) VALUES (%s, 'Nobody')$$, video_item_id), '23503')
FROM fx;

SELECT pg_temp.expect_error('T22', 'duplicate ISBN is rejected',
    format($$INSERT INTO book (item_id, isbn) SELECT %s, '9780000000002'$$, video_item_id), '23505')
FROM fx;

SELECT pg_temp.expect_error('T23', 'user with a malformed email is rejected',
    $$INSERT INTO library_user (name, email) VALUES ('Bad', 'not-an-email')$$, '23514');

SELECT pg_temp.expect_error('T24', 'user with a duplicate email is rejected',
    $$INSERT INTO library_user (name, email) VALUES ('Dup', 'qa.patron@queryme.example')$$, '23505');

SELECT pg_temp.expect_error('T25', 'user with an unknown role is rejected',
    $$INSERT INTO library_user (name, email, role) VALUES ('Bad', 'role@queryme.example', 'superhero')$$, '23514');

SELECT pg_temp.expect_error('T26', 'copy with an unknown status is rejected',
    format($$INSERT INTO copy (item_id, status) VALUES (%s, 'misplaced')$$, item_id), '23514')
FROM fx;

SELECT pg_temp.expect_error('T27', 'loan due before its checkout date is rejected',
    format($$INSERT INTO loan (copy_id, user_id, checkout_date, due_date) VALUES (%s, %s, DATE '2026-01-10', DATE '2026-01-01')$$,
           copy_id, user_id), '23514')
FROM fx;

SELECT pg_temp.expect_error('T28', 'loan returned before its checkout date is rejected',
    format($$INSERT INTO loan (copy_id, user_id, checkout_date, due_date, return_date)
             VALUES (%s, %s, DATE '2026-01-10', DATE '2026-01-24', DATE '2026-01-05')$$, copy_id, user_id), '23514')
FROM fx;

SELECT pg_temp.expect_error('T29', 'loan for a non-existent user is rejected',
    format($$INSERT INTO loan (copy_id, user_id) VALUES (%s, -1)$$, copy_id), '23503')
FROM fx;

SELECT pg_temp.expect_error('T30', 'loan for a non-existent copy is rejected',
    format($$INSERT INTO loan (copy_id, user_id) VALUES (-1, %s)$$, user_id), '23503')
FROM fx;

-- One open loan is fine; a second open loan for the same copy must fail.
SELECT pg_temp.lives_ok('T31', 'first open loan on a copy is accepted',
    format($$INSERT INTO loan (copy_id, user_id) VALUES (%s, %s)$$, copy_id, user_id))
FROM fx;
SELECT pg_temp.expect_error('T32', 'second open loan on the same copy is rejected',
    format($$INSERT INTO loan (copy_id, user_id) VALUES (%s, %s)$$, copy_id, user_id), '23505')
FROM fx;

SELECT pg_temp.expect_error('T33', 'deleting an item that still has copies is blocked (ON DELETE RESTRICT)',
    format($$DELETE FROM item WHERE item_id = %s$$, item_id), '23503,23001')
FROM fx;

SELECT pg_temp.expect_error('T34', 'deleting a user with loan history is blocked (ON DELETE RESTRICT)',
    format($$DELETE FROM library_user WHERE user_id = %s$$, user_id), '23503,23001')
FROM fx;

ROLLBACK;
