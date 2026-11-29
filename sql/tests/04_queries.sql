-- =====================================================================
-- 04_queries.sql  --  Do the three report queries return the right rows?
--
-- Each query file in sql/queries/ is executed exactly as committed and its
-- output is compared with an independent "reference" computation written
-- directly against the base tables (not the views).
-- Run from the repo root, because the query files are read with `cat`.
-- =====================================================================
BEGIN;
\ir _helpers.sql

\set q_overdue `cat sql/queries/overdue.sql`
\set q_demand  `cat sql/queries/demand.sql`
\set q_author  `cat sql/queries/author.sql`

SELECT pg_temp.capture('res_overdue', :'q_overdue');
SELECT pg_temp.capture('res_demand',  :'q_demand');
SELECT pg_temp.capture('res_author',  :'q_author');

-- ---------- Overdue loans (sql/queries/overdue.sql) ----------
CREATE TEMP TABLE ref_overdue AS
SELECT row_number() OVER (ORDER BY l.due_date, l.loan_id) AS ord,
       l.loan_id, l.copy_id, u.name, i.title, l.due_date, CURRENT_DATE - l.due_date AS days_overdue
FROM loan l
JOIN copy c ON c.copy_id = l.copy_id
JOIN item i ON i.item_id = c.item_id
JOIN library_user u ON u.user_id = l.user_id
WHERE l.return_date IS NULL AND l.due_date < CURRENT_DATE
ORDER BY l.due_date, l.loan_id
LIMIT 25;

SELECT pg_temp.eq('T45', 'overdue: returns one page of 25 rows', (SELECT count(*) FROM res_overdue), 25::bigint);
SELECT pg_temp.eq('T46', 'overdue: rows and order match the reference computation',
    (SELECT count(*) FROM (
        (SELECT ord, loan_id, copy_id, name, title, due_date, days_overdue FROM res_overdue
         EXCEPT SELECT * FROM ref_overdue)
        UNION ALL
        (SELECT * FROM ref_overdue
         EXCEPT SELECT ord, loan_id, copy_id, name, title, due_date, days_overdue FROM res_overdue)) d),
    0::bigint);
SELECT pg_temp.ok('T47', 'overdue: every row is really overdue and still open',
    NOT EXISTS (SELECT 1 FROM res_overdue r JOIN loan l USING (loan_id)
                WHERE l.return_date IS NOT NULL OR l.due_date >= CURRENT_DATE OR r.days_overdue <= 0));
SELECT pg_temp.eq('T48', 'overdue: view total equals open loans past due',
    (SELECT count(*) FROM v_overdue_loans),
    (SELECT count(*) FROM loan WHERE return_date IS NULL AND due_date < CURRENT_DATE));

-- ---------- Demand by medium (sql/queries/demand.sql) ----------
CREATE TEMP TABLE ref_demand_counts AS
SELECT c.item_id, count(*) AS checkouts
FROM loan l JOIN copy c ON c.copy_id = l.copy_id
WHERE l.checkout_date BETWEEN CURRENT_DATE - 29 AND CURRENT_DATE
GROUP BY c.item_id;

SELECT pg_temp.ok('T49', 'demand: at most 3 titles per medium, positions numbered 1..n',
    NOT EXISTS (SELECT media_type FROM res_demand GROUP BY media_type
                HAVING count(*) > 3 OR min(position) <> 1 OR max(position) <> count(*)
                       OR count(DISTINCT position) <> count(*)));
SELECT pg_temp.ok('T50', 'demand: checkout counts match a direct count over loan and copy',
    NOT EXISTS (SELECT 1 FROM res_demand r LEFT JOIN ref_demand_counts d USING (item_id)
                WHERE d.checkouts IS DISTINCT FROM r.checkouts));
SELECT pg_temp.ok('T51', 'demand: no title outside the list beats the medium''s #3',
    NOT EXISTS (
        SELECT 1
        FROM ref_demand_counts d JOIN item i USING (item_id)
        JOIN (SELECT media_type, min(checkouts) AS floor_n, count(*) AS n FROM res_demand GROUP BY media_type) f
          ON f.media_type = i.media_type
        WHERE d.item_id NOT IN (SELECT item_id FROM res_demand)
          AND (d.checkouts > f.floor_n OR f.n < 3)));
SELECT pg_temp.ok('T52', 'demand: rows are sorted by checkouts (desc) within each medium',
    NOT EXISTS (SELECT 1 FROM res_demand a JOIN res_demand b
                  ON a.media_type = b.media_type AND a.position < b.position
                WHERE a.checkouts < b.checkouts));

-- ---------- Author availability (sql/queries/author.sql) ----------
CREATE TEMP TABLE ref_author AS
SELECT b.item_id, i.title, b.isbn,
       (SELECT count(*) FROM copy c WHERE c.item_id = b.item_id) AS total_copies,
       (SELECT count(*) FROM copy c WHERE c.item_id = b.item_id AND c.status = 'available') AS available_copies
FROM book b JOIN item i USING (item_id)
WHERE b.author = 'Meadows, Daisy';

SELECT pg_temp.eq('T53', 'author: one row per book by the author',
    (SELECT count(*) FROM res_author), (SELECT count(*) FROM ref_author));
SELECT pg_temp.eq('T54', 'author: titles, ISBNs and copy counts match the reference',
    (SELECT count(*) FROM (
        (SELECT item_id, title, isbn, total_copies, available_copies FROM res_author EXCEPT SELECT * FROM ref_author)
        UNION ALL
        (SELECT * FROM ref_author EXCEPT SELECT item_id, title, isbn, total_copies, available_copies FROM res_author)) d),
    0::bigint);
SELECT pg_temp.ok('T55', 'author: available copies never exceed total copies',
    NOT EXISTS (SELECT 1 FROM res_author WHERE available_copies > total_copies));

ROLLBACK;
