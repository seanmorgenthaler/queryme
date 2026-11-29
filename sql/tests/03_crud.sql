-- =====================================================================
-- 03_crud.sql  --  Create / Read / Update / Delete on the main entities.
-- All changes are rolled back at the end.
-- =====================================================================
BEGIN;
\ir _helpers.sql

-- ---------- CREATE ----------
CREATE TEMP TABLE new_item AS
WITH i AS (
    INSERT INTO item (title, publisher, media_type, publishing_date, dewey_decimal_id)
    VALUES ('Database Systems: QA Edition', 'QueryMe Press', 'book', DATE '2026-09-01', '005.74')
    RETURNING item_id
)
SELECT item_id FROM i;
INSERT INTO book (item_id, author, isbn) SELECT item_id, 'Vinob, Sreelakshmy', '9780000000019' FROM new_item;

SELECT pg_temp.eq('T35', 'CREATE: new book visible in v_catalog with its author',
    (SELECT author FROM v_catalog WHERE item_id = (SELECT item_id FROM new_item))::text, 'Vinob, Sreelakshmy'::text);

INSERT INTO copy (item_id) SELECT item_id FROM new_item, generate_series(1, 3);
SELECT pg_temp.eq('T36', 'CREATE: three copies added, all available',
    (SELECT format('%s/%s', available_copies, total_copies) FROM v_item_availability
     WHERE item_id = (SELECT item_id FROM new_item)), '3/3'::text);

-- ---------- READ ----------
SELECT pg_temp.eq('T37', 'READ: lookup by ISBN joins item and book',
    (SELECT i.title FROM book b JOIN item i USING (item_id) WHERE b.isbn = '9780000000019')::text,
    'Database Systems: QA Edition'::text);

SELECT pg_temp.ok('T38', 'READ: v_catalog returns subtype-specific columns for every media type',
    (SELECT count(DISTINCT media_type) FROM v_catalog) = 4
    AND EXISTS (SELECT 1 FROM v_catalog WHERE media_type = 'book' AND author IS NOT NULL));

-- ---------- UPDATE ----------
UPDATE item SET title = 'Database Systems: QA Edition (2nd ed.)', publisher = 'QueryMe University Press'
WHERE item_id = (SELECT item_id FROM new_item);
SELECT pg_temp.eq('T39', 'UPDATE: title and publisher changed',
    (SELECT title || ' / ' || publisher FROM item WHERE item_id = (SELECT item_id FROM new_item))::text,
    'Database Systems: QA Edition (2nd ed.) / QueryMe University Press'::text);

UPDATE copy SET status = 'damaged'
WHERE copy_id = (SELECT min(copy_id) FROM copy WHERE item_id = (SELECT item_id FROM new_item));
SELECT pg_temp.eq('T40', 'UPDATE: damaged copy no longer counts as available',
    (SELECT format('%s/%s', available_copies, total_copies) FROM v_item_availability
     WHERE item_id = (SELECT item_id FROM new_item)), '2/3'::text);

CREATE TEMP TABLE new_user AS
WITH u AS (INSERT INTO library_user (name, email) VALUES ('CRUD Patron', 'crud.patron@queryme.example') RETURNING user_id)
SELECT user_id FROM u;
UPDATE library_user SET status = 'suspended' WHERE user_id = (SELECT user_id FROM new_user);
SELECT pg_temp.eq('T41', 'UPDATE: patron status changed to suspended',
    (SELECT status FROM library_user WHERE user_id = (SELECT user_id FROM new_user))::text, 'suspended'::text);

-- Return an open, overdue loan: it must leave the overdue view and free the copy.
CREATE TEMP TABLE ret AS
SELECT loan_id, copy_id FROM v_overdue_loans ORDER BY due_date, loan_id LIMIT 1;
UPDATE loan SET return_date = CURRENT_DATE WHERE loan_id = (SELECT loan_id FROM ret);
UPDATE copy SET status = 'available' WHERE copy_id = (SELECT copy_id FROM ret);
SELECT pg_temp.ok('T42', 'UPDATE: returning an overdue loan removes it from v_overdue_loans and frees the copy',
    NOT EXISTS (SELECT 1 FROM v_overdue_loans WHERE loan_id = (SELECT loan_id FROM ret))
    AND (SELECT status FROM copy WHERE copy_id = (SELECT copy_id FROM ret)) = 'available');

-- ---------- DELETE ----------
DELETE FROM copy WHERE item_id = (SELECT item_id FROM new_item);
DELETE FROM item WHERE item_id = (SELECT item_id FROM new_item);
SELECT pg_temp.ok('T43', 'DELETE: removing an item cascades to its book subtype row',
    NOT EXISTS (SELECT 1 FROM item WHERE item_id = (SELECT item_id FROM new_item))
    AND NOT EXISTS (SELECT 1 FROM book WHERE item_id = (SELECT item_id FROM new_item)));

DELETE FROM library_user WHERE user_id = (SELECT user_id FROM new_user);
SELECT pg_temp.ok('T44', 'DELETE: a user with no loan history can be deleted',
    NOT EXISTS (SELECT 1 FROM library_user WHERE user_id = (SELECT user_id FROM new_user)));

ROLLBACK;
