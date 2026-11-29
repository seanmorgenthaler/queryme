"""Two circulation desks operating on one disposable copy and patron."""
import argparse
import os
from datetime import timedelta
from uuid import uuid4

import psycopg


def connect():
    return psycopg.connect(dbname=os.getenv("PGDATABASE", "queryme_library"), autocommit=True)


def check(label, actual, expected):
    if actual != expected:
        raise AssertionError(f"{label}: expected {expected}, saw {actual}")
    print(f"{label}: {actual}")


def state(conn, copy_id):
    return conn.execute("""
        SELECT c.status, count(l.loan_id)
        FROM copy AS c LEFT JOIN loan AS l ON l.copy_id = c.copy_id AND l.return_date IS NULL
        WHERE c.copy_id = %s GROUP BY c.status
    """, (copy_id,)).fetchone()


def create_fixture(conn):
    with conn.transaction():
        patron = conn.execute("""
            INSERT INTO library_user (name, email)
            VALUES ('Transaction demo', %s) RETURNING user_id
        """, (f"demo-{uuid4().hex}@queryme.example",)).fetchone()[0]
        copy = conn.execute("""
            INSERT INTO copy (item_id)
            SELECT item_id FROM item ORDER BY item_id LIMIT 1 RETURNING copy_id
        """).fetchone()
        if copy is None:
            raise RuntimeError("Build and seed the database before running the demo")
        return patron, copy[0]


def checkout(a, b, patron, copy):
    print("\nAtomicity and isolation")
    try:
        with a.transaction():
            a.execute("SELECT checkout_copy(%s, %s, CURRENT_DATE - 1)", (copy, patron))
    except psycopg.errors.CheckViolation as exc:
        check("Invalid due date rolled back", exc.sqlstate, "23514")
    else:
        raise AssertionError("Invalid due date accepted")
    check("B after rollback", state(b, copy), ("available", 0))

    with a.transaction():
        loan = a.execute("SELECT checkout_copy(%s, %s, CURRENT_DATE + 14)",
                         (copy, patron)).fetchone()[0]
        check("A before commit", state(a, copy), ("checked_out", 1))
        check("B before commit", state(b, copy), ("available", 0))
    check("B after commit", state(b, copy), ("checked_out", 1))

    print("\nConsistency")
    try:
        b.execute("INSERT INTO loan (copy_id, user_id) VALUES (%s, %s)", (copy, patron))
    except psycopg.errors.UniqueViolation as exc:
        check("Duplicate open loan rejected", exc.sqlstate, "23505")
    else:
        raise AssertionError("Duplicate open loan accepted")
    check("B after duplicate attempt", state(b, copy), ("checked_out", 1))
    return loan


def deadline(conn, loan):
    return conn.execute("SELECT due_date FROM loan WHERE loan_id = %s", (loan,)).fetchone()[0]


def set_deadline(conn, loan, date):
    conn.execute("UPDATE loan SET due_date = %s WHERE loan_id = %s", (date, loan))


def read_twice(a, b, loan, start, level):
    print(f"\nTwo reads / {level}")
    set_deadline(b, loan, start)
    with a.transaction():
        a.execute(f"SET TRANSACTION ISOLATION LEVEL {level} READ ONLY")
        check("A first read", deadline(a, loan), start)
        set_deadline(b, loan, start + timedelta(days=7))  # B commits in autocommit mode
        expected = start + timedelta(days=7) if level == "READ COMMITTED" else start
        check("A second read after B commits", deadline(a, loan), expected)
    check("A new transaction", deadline(a, loan), start + timedelta(days=7))


def renew_twice(a, b, loan, start, level):
    print(f"\nTwo seven-day renewals / {level}")
    set_deadline(a, loan, start)
    week = timedelta(days=7)
    # Both clients calculate an absolute new deadline from the same initial read.
    try:
        with b.transaction():
            b.execute(f"SET TRANSACTION ISOLATION LEVEL {level}")
            b_read = deadline(b, loan)
            with a.transaction():
                a.execute(f"SET TRANSACTION ISOLATION LEVEL {level}")
                a_read = deadline(a, loan)
                check("A and B initially read", (a_read, b_read), (start, start))
                set_deadline(a, loan, a_read + week)
            set_deadline(b, loan, b_read + week)
    except psycopg.errors.SerializationFailure as exc:
        if level == "READ COMMITTED":
            raise
        check("B rolled back on stale write", exc.sqlstate, "40001")
        # Retry the entire read/compute/write decision using a fresh snapshot.
        with b.transaction():
            b.execute(f"SET TRANSACTION ISOLATION LEVEL {level}")
            set_deadline(b, loan, deadline(b, loan) + week)
    else:
        if level == "SERIALIZABLE":
            raise AssertionError("Expected B's stale write to abort")
    expected = start + (week if level == "READ COMMITTED" else 2 * week)
    check("Committed deadline", deadline(a, loan), expected)


def committed_record(conn, loan):
    return conn.execute("""
        SELECT l.loan_id, l.copy_id, l.user_id, l.due_date, c.status
        FROM loan AS l JOIN copy AS c USING (copy_id)
        WHERE l.loan_id = %s AND l.return_date IS NULL
    """, (loan,)).fetchone()


def demo(pause):
    with connect() as setup:
        patron, copy = create_fixture(setup)
    try:
        with connect() as a, connect() as b:
            print("PostgreSQL", a.info.server_version, "| backend PIDs",
                  a.info.backend_pid, b.info.backend_pid)
            loan = checkout(a, b, patron, copy)
            start = deadline(a, loan)
            for level in ("READ COMMITTED", "REPEATABLE READ"):
                read_twice(a, b, loan, start, level)
            for level in ("READ COMMITTED", "SERIALIZABLE"):
                renew_twice(a, b, loan, start, level)

            print("\nDurability")
            row = committed_record(a, loan)
            started = a.execute("SELECT pg_postmaster_start_time()").fetchone()[0]
            settings = a.execute("SELECT current_setting('fsync'), current_setting('synchronous_commit')").fetchone()
            print("fsync and synchronous_commit:", settings)
            print("Before disconnect:", row)
        if pause:
            input("Restart your disposable local PostgreSQL cluster, then press Enter. ")
        with connect() as fresh:
            restarted = fresh.execute("SELECT pg_postmaster_start_time()").fetchone()[0] != started
            if pause:
                check("Database server restarted", restarted, True)
            check("After restart" if restarted else "After reconnect", committed_record(fresh, loan), row)
    finally:
        # All IDs were generated for this run. Leave the seeded history untouched.
        with connect() as cleanup, cleanup.transaction():
            cleanup.execute("DELETE FROM loan WHERE copy_id = %s", (copy,))
            cleanup.execute("DELETE FROM copy WHERE copy_id = %s", (copy,))
            cleanup.execute("DELETE FROM library_user WHERE user_id = %s", (patron,))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pause-for-restart", action="store_true",
                        help="pause after both sessions close to verify durability across a local server restart")
    demo(parser.parse_args().pause_for_restart)
