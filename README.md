# queryme
CMPE180B Project Repo

Sections 3 and 4 cover three library queries, their measured PostgreSQL plans,
and two-session checkout and renewal experiments.
[Report and reproduction steps](docs/library-queries-and-transactions.md)

Section 5 adds 77 automated test cases covering data integrity, constraints, CRUD,
the report queries, transactions, index usage and two-session concurrency.
Section 6 adds pg_dump backup, verified restore and a recovery drill.
[Test cases and results](docs/test-cases-and-results.md) ·
[Backup and recovery plan](docs/backup-and-recovery.md)

```sh
./scripts/run_tests.sh          # run all tests, save docs/evidence/test-results.txt
./scripts/backup.sh             # backups/queryme_library_<time>.dump + .manifest
./scripts/restore.sh <dump>     # restore into queryme_library_restore and verify
./scripts/recovery_drill.sh     # disaster simulation on scratch databases
```
