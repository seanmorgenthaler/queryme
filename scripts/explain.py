"""Capture comparable query output and plans on a disposable QueryMe build."""
import os
from pathlib import Path

import psycopg

SQL = Path(__file__).resolve().parents[1] / "sql"
QUERIES = ("overdue", "demand", "author")
INDEXES = ("idx_loan_open_due", "idx_loan_checkout", "idx_book_author", "idx_copy_item")


def measure(conn, phase):
    results = {}
    for name in QUERIES:
        query = (SQL / "queries" / f"{name}.sql").read_text()
        explain = "EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) " + query
        conn.execute(explain).fetchall()  # one warm-up per query in each phase
        print(f"\n{phase} / {name}")
        for line, in conn.execute(explain):
            print(line)
        results[name] = conn.execute(query).fetchall()
    return results


if __name__ == "__main__":
    with psycopg.connect(dbname=os.getenv("PGDATABASE", "queryme_library")) as conn:
        # DDL is transactional. Release locks and restore the starting indexes on exit.
        with conn.transaction(force_rollback=True):
            conn.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
            print("PostgreSQL, report date:", conn.execute(
                "SELECT current_setting('server_version'), CURRENT_DATE").fetchone())
            for idx in INDEXES:
                conn.execute(f"DROP INDEX IF EXISTS {idx}")
            before = measure(conn, "before")
            conn.execute((SQL / "03_indexes.sql").read_text())
            after = measure(conn, "after")
            if before != after:
                raise RuntimeError("Ordered results changed after index creation")
            for name, rows in after.items():
                print(name, "| identical ordered rows:", len(rows), "| first:", rows[:1])
