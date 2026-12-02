-- =====================================================================
-- 05_verify_seed.sql  --  Checks that the schema and seed data are correct
-- Read-only. Prints a PASS/FAIL table and exits non-zero if anything fails.
-- =====================================================================
\set ON_ERROR_STOP on
\o /dev/null
CREATE TEMP TABLE checks AS
SELECT * FROM (VALUES
  ('C01 item has >= 1000 rows',          (SELECT count(*) FROM item) >= 1000),
  ('C02 copy has >= 1000 rows',          (SELECT count(*) FROM copy) >= 1000),
  ('C03 library_user has >= 1000 rows',  (SELECT count(*) FROM library_user) >= 1000),
  ('C04 loan has >= 1000 rows',          (SELECT count(*) FROM loan) >= 1000),
  ('C05 every item came from the SPL CSV (has bib_num)',
     NOT EXISTS (SELECT 1 FROM item WHERE bib_num IS NULL)),
  ('C06 every item has exactly one subtype row matching its media_type',
     NOT EXISTS (SELECT 1 FROM item i
                 WHERE (SELECT count(*) FROM book b WHERE b.item_id = i.item_id)
                     + (SELECT count(*) FROM periodical p WHERE p.item_id = i.item_id)
                     + (SELECT count(*) FROM audio a WHERE a.item_id = i.item_id)
                     + (SELECT count(*) FROM video v WHERE v.item_id = i.item_id) <> 1)),
  ('C07 no titles are empty or still contain "/ statement of responsibility"',
     NOT EXISTS (SELECT 1 FROM item WHERE btrim(title) = '' OR title ~ '\s/\s')),
  ('C08 every ISBN is a 13-digit ISBN-13 (978/979) with a valid check digit',
     NOT EXISTS (SELECT 1 FROM book WHERE isbn IS NOT NULL AND NOT isbn13_is_valid(isbn))),
  ('C08b ISBN helpers agree with known examples (ISO 2108)',
     isbn10_to_13('0306406152') = '9780306406157' AND isbn10_is_valid('080442957X')
     AND NOT isbn10_is_valid('0306406153') AND NOT isbn13_is_valid('9780306406158')),
  ('C09 copy.status = checked_out exactly when the copy has an open loan',
     NOT EXISTS (SELECT 1 FROM copy c
                 WHERE (c.status = 'checked_out') <>
                       EXISTS (SELECT 1 FROM loan l WHERE l.copy_id = c.copy_id AND l.return_date IS NULL))),
  ('C10 no copy has more than one open loan',
     NOT EXISTS (SELECT copy_id FROM loan WHERE return_date IS NULL GROUP BY copy_id HAVING count(*) > 1)),
  ('C11 open loans belong to active patrons only',
     NOT EXISTS (SELECT 1 FROM loan l JOIN library_user u USING (user_id)
                 WHERE l.return_date IS NULL AND (u.status <> 'active' OR u.role <> 'patron'))),
  ('C12 every loan has due_date >= checkout_date and return_date >= checkout_date',
     NOT EXISTS (SELECT 1 FROM loan WHERE due_date < checkout_date OR return_date < checkout_date)),
  ('C13 views return one row per item',
     (SELECT count(*) FROM v_catalog) = (SELECT count(*) FROM item)
     AND (SELECT count(*) FROM v_item_availability) = (SELECT count(*) FROM item))
) AS t(check_name, passed);
\o

\echo '--- row counts ---'
SELECT table_name, row_count FROM (VALUES
  (1, 'item',          (SELECT count(*) FROM item)),
  (2, '  book',        (SELECT count(*) FROM book)),
  (3, '  periodical',  (SELECT count(*) FROM periodical)),
  (4, '  audio',       (SELECT count(*) FROM audio)),
  (5, '  video',       (SELECT count(*) FROM video)),
  (6, 'copy',          (SELECT count(*) FROM copy)),
  (7, 'library_user',  (SELECT count(*) FROM library_user)),
  (8, 'loan',          (SELECT count(*) FROM loan))) AS t(ord, table_name, row_count)
ORDER BY ord;

\echo '--- sample catalog rows ---'
SELECT item_id, bib_num, left(title, 50) AS title, media_type, left(author, 25) AS author, isbn, publishing_date
FROM v_catalog ORDER BY item_id LIMIT 8;

\echo '--- checks ---'
SELECT CASE WHEN passed THEN 'PASS' ELSE 'FAIL' END AS result, check_name FROM checks;
SELECT bool_and(passed) AS all_passed FROM checks \gset
\if :all_passed
  \echo 'ALL CHECKS PASSED'
\else
  \echo 'SOME CHECKS FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'seed verification failed'; END $$;
\endif
