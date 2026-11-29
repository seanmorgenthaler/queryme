# Library queries and transactions

## 3. Query creation and optimization

The repository build loaded 18,337 titles and 23,677 copies from the Seattle Public Library catalog sample, plus 2,000 generated users and 100,600 loans. The following timings come from one local PostgreSQL 16.2 run on the seed date. The runner compares every ordered result row before and after indexing.

| Query | Rows returned | Before | After | Shared buffer hits, before → after |
| --- | ---: | ---: | ---: | ---: |
| Oldest overdue loans | 25 | 2.829 ms | 0.097 ms | 1,087 → 232 |
| Top titles per medium | 12 | 8.445 ms | 3.591 ms | 1,051 → 419 |
| Books by Daisy Meadows | 25 | 2.001 ms | 0.108 ms | 359 → 173 |

**Oldest overdue loans.** The circulation desk needs the 25 longest-outstanding loans, with the patron name and title. The query uses the existing overdue view and orders ties by loan ID. The baseline scanned the integrity index for all 600 open loans, filtered to 300 overdue loans and sorted. A partial index on (due_date, loan_id) supplies queue order and stops after 25 matches. A loan due today stays off the list. [SQL](../sql/queries/overdue.sql)

**Demand by medium.** Collection managers can compare the three most borrowed titles within each medium over the last 30 calendar days. The query counts checkout events across copies and uses ROW_NUMBER within each medium, breaking ties by item ID. The baseline scanned the full loan history for 600 qualifying rows. With the checkout-date index, a bitmap index scan located those entries and the heap scan visited five heap blocks. Including copy_id also allows an index-only plan when page visibility and query costs favor it. [SQL](../sql/queries/demand.sql)

**Author and availability.** An exact-author search for “Meadows, Daisy” returns each book, its ISBN and physical holdings. Counting the left-joined copy ID retains zero-copy titles. Only available copies count as borrowable. The baseline read all 15,282 book records and 23,677 copies. The author index located 25 books and the copy(item_id) index served the subsequent inventory lookups. The result included two available copies of *Fern, the green fairy*. [SQL](../sql/queries/author.sql)

The runner uses EXPLAIN (ANALYZE, BUFFERS, TIMING OFF), warms each query once per phase and measures the next run under one repeatable-read snapshot. The four workload indexes are recreated inside a rolled-back benchmark transaction. Primary keys and the existing unique open-loan index stay active. Index maintenance costs writes and storage, particularly for the checkout-date index covering the entire loan history. Seed date, statistics, visibility and hardware can affect the measured times. [Index definitions](../sql/03_indexes.sql) · [Full before-and-after EXPLAIN output](evidence/query-plans.txt)

## 4. Transactions and concurrency

The checkout function verifies that a user is active, conditionally claims an available copy, and inserts the loan under the caller’s transaction. The conditional update locks the copy. If a concurrent desk has already claimed it, the checkout fails. [Checkout SQL](../sql/04_checkout.sql)

```sql
-- In psql, set copy_id and user_id to an available copy and an active borrower.
BEGIN;
SELECT checkout_copy(:copy_id, :user_id, CURRENT_DATE + 14);
COMMIT;
```

| Property | Experiment | Observed result |
| --- | --- | --- |
| Atomicity | Claim the copy, then supply a due date before checkout. | The insert failed with 23514. After rollback the copy was available and had zero open loans. |
| Consistency | Insert a duplicate open loan for a checked-out copy. | The existing unique index rejected it with 23505. Exactly one open loan remained. |
| Isolation | Desk B reads while A has changed the copy and inserted the loan. | A saw checked_out and one loan. B saw available and zero until A committed, then checked_out and one. |
| Durability | Commit, close both sessions, stop the disposable server in immediate mode, and restart. | With fsync and synchronous_commit on, a new connection recovered the same loan 100602 for copy 23678, including its final due date and status. |

**Nonrepeatable read.** A read a December 13 deadline. B extended the loan to December 20 and committed. Reading again within the same READ COMMITTED transaction, A saw December 20. Under REPEATABLE READ, A saw December 13 both times and saw December 20 in its next transaction. Use the stable snapshot when multiple reads must describe one inventory report.

**Lost renewal.** Both desks read December 13 and each calculated a seven-day extension. A wrote December 20 and committed before B wrote its previously calculated date. At READ COMMITTED the final date was December 20, so one extension was lost. At SERIALIZABLE, PostgreSQL rejected B’s stale update with 40001. B retried the whole read/compute/write transaction, read December 20 and committed December 27. [Two-session driver](../scripts/transactions.py) · [Recorded outcomes](evidence/transactions.txt)

## Reproduce

From the repository root, point the usual libpq settings (PGHOST, PGPORT, PGUSER, etc.) at a disposable PostgreSQL server. The existing build script recreates the library tables and reloads the CSV. The examples use queryme_library by default. Both Python drivers use psycopg 3.

```sh
./scripts/build.sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install 'psycopg[binary]==3.3.9'
python scripts/explain.py
python scripts/transactions.py
```

Run each query directly with psql, e.g. `psql -d queryme_library -f sql/queries/overdue.sql`. Run the benchmark on a disposable build because its transactional index changes acquire table locks. The transaction driver creates one patron and one copy of a seeded title, then removes its demonstration rows. Its ordinary durability check reconnects. To repeat the restart experiment, run `python scripts/transactions.py --pause-for-restart`, restart your disposable local server when prompted, and press Enter. The driver also verifies that the server start time changed.
