-- =====================================================================
-- _helpers.sql  --  tiny assertion library for the QueryMe test suite
--
-- Every helper lives in pg_temp, so nothing is created in the shared
-- database: the functions vanish when the session ends. Each test file
-- runs inside BEGIN ... ROLLBACK, so fixtures and data changes are undone.
--
-- Output: one NOTICE per check, in the form
--     PASS|<test id>|<description>
--     FAIL|<test id>|<description>|<detail>
-- scripts/run_tests.sh collects these lines into docs/evidence/test-results.txt.
-- =====================================================================

-- Assert that a condition is true.
CREATE FUNCTION pg_temp.ok(test_id text, descr text, cond boolean, detail text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF cond IS TRUE THEN
        RAISE NOTICE 'PASS|%|%', test_id, descr;
    ELSE
        RAISE NOTICE 'FAIL|%|%|%', test_id, descr,
            COALESCE(detail, 'condition evaluated to ' || COALESCE(cond::text, 'NULL'));
    END IF;
END;
$$;

-- Assert that two values are equal (compared as text, so it works for any type).
CREATE FUNCTION pg_temp.eq(test_id text, descr text, actual anyelement, expected anyelement)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_temp.ok(test_id, descr || ' [' || COALESCE(actual::text, 'NULL') || ']',
                       actual IS NOT DISTINCT FROM expected,
                       'expected ' || COALESCE(expected::text, 'NULL') || ', got ' || COALESCE(actual::text, 'NULL'));
END;
$$;

-- Assert that a statement fails with a specific SQLSTATE.
-- The statement runs in a subtransaction, so it never leaves changes behind,
-- even if it unexpectedly succeeds.
CREATE FUNCTION pg_temp.expect_error(test_id text, descr text, stmt text, want_state text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE stmt;
        RAISE EXCEPTION 'statement succeeded' USING ERRCODE = 'QA001';
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE = ANY (string_to_array(want_state, ',')) THEN
            RAISE NOTICE 'PASS|%|% (rejected with SQLSTATE %)', test_id, descr, SQLSTATE;
        ELSIF SQLSTATE = 'QA001' THEN
            RAISE NOTICE 'FAIL|%|%|statement succeeded but should have failed with %', test_id, descr, want_state;
        ELSE
            RAISE NOTICE 'FAIL|%|%|expected SQLSTATE %, got % (%)', test_id, descr, want_state, SQLSTATE, SQLERRM;
        END IF;
    END;
END;
$$;

-- Assert that a statement runs without error (in a subtransaction that is kept).
CREATE FUNCTION pg_temp.lives_ok(test_id text, descr text, stmt text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE stmt;
    RAISE NOTICE 'PASS|%|%', test_id, descr;
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'FAIL|%|%|raised % (%)', test_id, descr, SQLSTATE, SQLERRM;
END;
$$;

-- Remove trailing semicolons/whitespace so a query file can be embedded in other SQL.
CREATE FUNCTION pg_temp.strip(q text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT regexp_replace(q, '[;[:space:]]+$', '')
$$;

-- Materialise the result of a query file into a temp table, keeping row order in "ord".
CREATE FUNCTION pg_temp.capture(tbl text, q text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE format('CREATE TEMP TABLE %I AS SELECT row_number() OVER () AS ord, r.* FROM (%s) AS r',
                   tbl, pg_temp.strip(q));
END;
$$;

-- Return the EXPLAIN plan of a query as one text block.
CREATE FUNCTION pg_temp.plan_of(q text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    line text;
    plan text := '';
BEGIN
    FOR line IN EXECUTE 'EXPLAIN ' || pg_temp.strip(q) LOOP
        plan := plan || line || E'\n';
    END LOOP;
    RETURN plan;
END;
$$;
