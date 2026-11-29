-- =====================================================================
-- 06_indexes.sql  --  Does the planner use the optimisation indexes?
-- Checks the EXPLAIN plan of each report query for the index that
-- sql/03_indexes.sql created for it, and compares estimated cost with the
-- index disabled (planner settings are local to this transaction).
-- Run from the repo root.
-- =====================================================================
BEGIN;
\ir _helpers.sql

\set q_overdue `cat sql/queries/overdue.sql`
\set q_demand  `cat sql/queries/demand.sql`
\set q_author  `cat sql/queries/author.sql`

SELECT pg_temp.ok('T66', 'overdue query uses idx_loan_open_due',
    position('idx_loan_open_due' IN pg_temp.plan_of(:'q_overdue')) > 0, pg_temp.plan_of(:'q_overdue'));
SELECT pg_temp.ok('T67', 'demand query uses idx_loan_checkout',
    position('idx_loan_checkout' IN pg_temp.plan_of(:'q_demand')) > 0, pg_temp.plan_of(:'q_demand'));
SELECT pg_temp.ok('T68', 'author query uses idx_book_author',
    position('idx_book_author' IN pg_temp.plan_of(:'q_author')) > 0, pg_temp.plan_of(:'q_author'));

-- Estimated total cost with all access paths vs. sequential scans only.
CREATE FUNCTION pg_temp.total_cost(q text) RETURNS numeric LANGUAGE plpgsql AS $$
DECLARE plan json;
BEGIN
    EXECUTE 'EXPLAIN (FORMAT JSON) ' || pg_temp.strip(q) INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Total Cost')::numeric;
END;
$$;

CREATE TEMP TABLE cost_with AS
SELECT 'overdue' AS q, pg_temp.total_cost(:'q_overdue') AS c
UNION ALL SELECT 'demand', pg_temp.total_cost(:'q_demand')
UNION ALL SELECT 'author', pg_temp.total_cost(:'q_author');

SET LOCAL enable_indexscan = off;
SET LOCAL enable_bitmapscan = off;
SET LOCAL enable_indexonlyscan = off;

CREATE TEMP TABLE cost_without AS
SELECT 'overdue' AS q, pg_temp.total_cost(:'q_overdue') AS c
UNION ALL SELECT 'demand', pg_temp.total_cost(:'q_demand')
UNION ALL SELECT 'author', pg_temp.total_cost(:'q_author');

SELECT pg_temp.ok('T' || (68 + row_number() OVER (ORDER BY w.q)), format('%s: estimated cost %s with index vs %s without (%sx cheaper)',
                                w.q, w.c, wo.c, round(wo.c / NULLIF(w.c, 0), 1)),
                  w.c < wo.c)
FROM cost_with w JOIN cost_without wo USING (q)
ORDER BY w.q;

ROLLBACK;
