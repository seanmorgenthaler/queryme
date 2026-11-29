-- =====================================================================
-- 01_data_integrity.sql  --  Is the loaded database complete and consistent?
-- Read-only checks on the seeded data. Run from the repo root:
--     psql -X -f sql/tests/01_data_integrity.sql
-- =====================================================================
BEGIN;
\ir _helpers.sql

-- T01-T05: the assignment requires at least 1,000 rows in every major table.
SELECT pg_temp.ok('T01', 'item has at least 1,000 rows (' || count(*) || ')', count(*) >= 1000) FROM item;
SELECT pg_temp.ok('T02', 'book has at least 1,000 rows (' || count(*) || ')', count(*) >= 1000) FROM book;
SELECT pg_temp.ok('T03', 'copy has at least 1,000 rows (' || count(*) || ')', count(*) >= 1000) FROM copy;
SELECT pg_temp.ok('T04', 'library_user has at least 1,000 rows (' || count(*) || ')', count(*) >= 1000) FROM library_user;
SELECT pg_temp.ok('T05', 'loan has at least 1,000 rows (' || count(*) || ')', count(*) >= 1000) FROM loan;

-- T06: supertype/subtype design: every item has exactly one subtype row of its own media type.
SELECT pg_temp.eq('T06', 'items without exactly one matching subtype row',
    count(*), 0::bigint)
FROM (
    SELECT i.item_id,
           (b.item_id IS NOT NULL)::int + (p.item_id IS NOT NULL)::int
         + (a.item_id IS NOT NULL)::int + (v.item_id IS NOT NULL)::int AS n_subtypes,
           COALESCE(b.media_type, p.media_type, a.media_type, v.media_type) AS sub_type,
           i.media_type
    FROM item i
    LEFT JOIN book b       ON b.item_id = i.item_id
    LEFT JOIN periodical p ON p.item_id = i.item_id
    LEFT JOIN audio a      ON a.item_id = i.item_id
    LEFT JOIN video v      ON v.item_id = i.item_id
) s
WHERE n_subtypes <> 1 OR sub_type <> media_type;

-- T07-T08: referential integrity (no orphans).
SELECT pg_temp.eq('T07', 'copies pointing to a missing item', count(*), 0::bigint)
FROM copy c LEFT JOIN item i USING (item_id) WHERE i.item_id IS NULL;
SELECT pg_temp.eq('T08', 'loans pointing to a missing copy or user', count(*), 0::bigint)
FROM loan l
LEFT JOIN copy c USING (copy_id)
LEFT JOIN library_user u USING (user_id)
WHERE c.copy_id IS NULL OR u.user_id IS NULL;

-- T09-T11: circulation state is consistent between copy.status and open loans.
SELECT pg_temp.eq('T09', 'copies with more than one open loan', count(*), 0::bigint)
FROM (SELECT copy_id FROM loan WHERE return_date IS NULL GROUP BY copy_id HAVING count(*) > 1) d;
SELECT pg_temp.eq('T10', 'checked_out copies without an open loan', count(*), 0::bigint)
FROM copy c
WHERE c.status = 'checked_out'
  AND NOT EXISTS (SELECT 1 FROM loan l WHERE l.copy_id = c.copy_id AND l.return_date IS NULL);
SELECT pg_temp.eq('T11', 'open loans on copies not marked checked_out', count(*), 0::bigint)
FROM loan l JOIN copy c USING (copy_id)
WHERE l.return_date IS NULL AND c.status <> 'checked_out';

-- T12: date rules hold for every loan.
SELECT pg_temp.eq('T12', 'loans with impossible dates', count(*), 0::bigint)
FROM loan
WHERE due_date < checkout_date OR (return_date IS NOT NULL AND return_date < checkout_date);

-- T13: emails are unique (case-insensitive too) and well formed.
SELECT pg_temp.eq('T13', 'duplicate or malformed emails', count(*), 0::bigint)
FROM (
    SELECT lower(email) FROM library_user GROUP BY lower(email) HAVING count(*) > 1
    UNION ALL
    SELECT email FROM library_user WHERE email !~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
) d;

-- T14: the views expose one row per item (LEFT JOINs must not duplicate items).
SELECT pg_temp.eq('T14', 'v_catalog rows = item rows', (SELECT count(*) FROM v_catalog), (SELECT count(*) FROM item));
SELECT pg_temp.eq('T15', 'v_item_availability copies = copy rows',
    (SELECT sum(total_copies) FROM v_item_availability)::bigint, (SELECT count(*) FROM copy));

-- T16-T17: required database objects are deployed.
SELECT pg_temp.eq('T16', 'performance and integrity indexes present', count(*), 5::bigint)
FROM pg_indexes
WHERE schemaname = current_schema()
  AND indexname IN ('uq_loan_one_open_per_copy', 'idx_loan_open_due', 'idx_loan_checkout',
                    'idx_book_author', 'idx_copy_item');
SELECT pg_temp.ok('T17', 'checkout_copy(int, int, date) function present',
    to_regprocedure('checkout_copy(integer, integer, date)') IS NOT NULL);

ROLLBACK;
