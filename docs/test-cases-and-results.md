# 5. Test cases and results

The test suite checks the database at four levels: the loaded data, the schema's rules, the application operations (CRUD, report queries, checkout transactions), and behaviour under concurrent access. It contains 77 checks (T01–T77), and all of them passed on the latest run. Each check records an expected outcome, and the runner writes every PASS or FAIL line to a results file. [Full results](evidence/test-results.txt)

| Area | File | Checks | What it proves | Result |
| --- | --- | ---: | --- | --- |
| Data integrity | [01_data_integrity.sql](../sql/tests/01_data_integrity.sql) | 17 | Every major table has at least 1,000 rows. Every item has exactly one subtype row. No foreign key points at a missing row, and `copy.status` agrees with the open loans. | 17/17 pass |
| Constraints | [02_constraints.sql](../sql/tests/02_constraints.sql) | 17 | Invalid data is rejected with the right error code: bad media types, Dewey numbers and emails, duplicate ISBNs and emails, impossible loan dates, a second open loan on one copy, and deleting rows that are still referenced. | 17/17 pass |
| CRUD | [03_crud.sql](../sql/tests/03_crud.sql) | 10 | Create a book with copies, read it through the views, update titles, copy status and patron status, return an overdue loan, and delete with cascade. | 10/10 pass |
| Report queries | [04_queries.sql](../sql/tests/04_queries.sql) | 11 | The three committed queries are run unchanged. Their rows and order match an independent computation written against the base tables. | 11/11 pass |
| Transactions | [05_transactions.sql](../sql/tests/05_transactions.sql) | 10 | `checkout_copy()` refuses suspended patrons, missing copies, past due dates and double checkouts. A failed checkout leaves no partial change (atomicity), and `ROLLBACK TO SAVEPOINT` undoes only the second of two checkouts. | 10/10 pass |
| Indexes | [06_indexes.sql](../sql/tests/06_indexes.sql) | 6 | Each report query's plan uses the index built for it. Estimated cost falls 2.9× (author), 3.3× (demand) and 27× (overdue) compared with the same query with index scans disabled. | 6/6 pass |
| Concurrency | [test_concurrency.sh](../scripts/test_concurrency.sh) | 6 | Two real sessions race for one copy. Desk B blocks on A's row lock, then is refused once A commits, leaving exactly one loan. With `lock_timeout = 500ms`, B gives up with 55P03 instead of hanging. | 6/6 pass |

**How the tests stay safe on the shared RDS database.** Every SQL test file runs inside `BEGIN … ROLLBACK`, and its helper functions live in `pg_temp`. As a result, a test run leaves no rows, functions or tables behind. The suite was run on a freshly built database, and the row counts and the highest loan ID were the same before and after the run. Only the concurrency test needs committed rows, because two separate sessions have to see them. It creates one copy and two patrons with unique names and deletes them on exit, including after a failure.

**Do the tests catch real defects?** As a check, the `idx_loan_open_due` index and the email CHECK constraint were removed, and the suite was run again. It reported three failures: T16 (index missing), T23 (malformed email accepted) and T66 (overdue query no longer uses its index). It passed again once both were restored.

**Negative tests use SQLSTATE codes.** A rejected statement passes only if it fails with the expected code: 23502 for not-null, 23503 for a foreign key, 23505 for a unique violation, 23514 for a check violation, P0001 for a business-rule exception raised by `checkout_copy()`, and 55P03 for a lock timeout. A statement that fails for any other reason counts as a test failure, so a syntax error cannot pass by accident.

## Run the tests

From the repository root, with the libpq variables pointing at the database (see [backup-and-recovery.md](backup-and-recovery.md#connect-to-rds) for the RDS settings):

```sh
./scripts/run_tests.sh                 # prints results and updates docs/evidence/test-results.txt
./scripts/run_tests.sh --no-evidence   # prints only
psql -X -f sql/tests/03_crud.sql       # one file on its own; every check prints a PASS or FAIL notice
```

The runner exits non-zero if any check fails, so GitHub Actions runs it on every push after building the database.
