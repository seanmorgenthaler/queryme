-- =====================================================================
-- fingerprint.sql  --  content fingerprint of the QueryMe database.
--
-- One line per check:  key=value
--   rows.<table>  row count
--   md5.<table>   MD5 of every row, in primary-key order
--   seq.<table>   last value of the identity sequence (new IDs must not collide)
--   objects.*     views, functions and indexes that must exist
-- scripts/backup.sh stores this in the backup's .manifest file;
-- scripts/verify_backup.sh recomputes it on a restored database and compares.
-- =====================================================================
WITH t AS (
    SELECT 'item' AS tbl, count(*) AS n, md5(string_agg(x::text, E'\n' ORDER BY x.item_id)) AS h FROM item x
    UNION ALL SELECT 'book', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.item_id)) FROM book x
    UNION ALL SELECT 'periodical', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.item_id)) FROM periodical x
    UNION ALL SELECT 'audio', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.item_id)) FROM audio x
    UNION ALL SELECT 'video', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.item_id)) FROM video x
    UNION ALL SELECT 'library_user', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.user_id)) FROM library_user x
    UNION ALL SELECT 'copy', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.copy_id)) FROM copy x
    UNION ALL SELECT 'loan', count(*), md5(string_agg(x::text, E'\n' ORDER BY x.loan_id)) FROM loan x
)
SELECT line FROM (
    SELECT 1 AS grp, tbl, 'rows.' || tbl || '=' || n AS line FROM t
    UNION ALL
    SELECT 2, tbl, 'md5.' || tbl || '=' || COALESCE(h, 'empty') FROM t
    UNION ALL
    SELECT 3, tbl, 'seq.' || tbl || '=' || COALESCE(pg_sequence_last_value(pg_get_serial_sequence(tbl, col)), 0)
    FROM (VALUES ('item', 'item_id'), ('library_user', 'user_id'), ('copy', 'copy_id'), ('loan', 'loan_id')) s(tbl, col)
    UNION ALL
    SELECT 4, 'views', 'objects.views=' || string_agg(viewname, ',' ORDER BY viewname)
    FROM pg_views WHERE schemaname = current_schema()
    UNION ALL
    SELECT 4, 'functions', 'objects.functions=' || string_agg(proname, ',' ORDER BY proname)
    FROM pg_proc WHERE pronamespace = current_schema()::regnamespace
    UNION ALL
    SELECT 4, 'indexes', 'objects.indexes=' || count(*)
    FROM pg_indexes WHERE schemaname = current_schema()
) f
ORDER BY grp, tbl;
