# 6. Backup and recovery plan

The plan uses four layers of backup. Each layer covers a failure the others handle poorly. RDS backups recover the whole instance to a point in time. Logical `pg_dump` backups are portable and can restore a single table or a single set of rows. The repository can rebuild the original dataset from scratch. A scripted drill proves the logical backups restore correctly. [Drill output](evidence/backup-restore.txt)

## Backup layers

| Layer | What is saved | When | Kept for | Best for |
| --- | --- | --- | --- | --- |
| 1. RDS automated backups | Daily storage snapshot plus continuous transaction logs (about every 5 minutes) | Automatic | Backup retention period (7 days recommended) | Point-in-time recovery of the whole instance after corruption, a bad migration or a lost instance |
| 2. Manual RDS snapshots | Full instance snapshot | Before schema changes, before the demo, at the end of the semester | Until deleted | A known-good restore point that never expires |
| 3. Logical dump ([backup.sh](../scripts/backup.sh)) | `pg_dump` custom-format archive plus a manifest of row counts, per-table MD5 checksums, sequence values and SHA-256 | Nightly (cron) and before any risky change | 7 newest on disk, copies in S3 | Restoring one table or one set of rows, moving to another server or version, keeping an offsite copy |
| 4. Source in Git | Schema, indexes, functions, seed data CSV and build script | Every commit | Permanent | Rebuilding the starting dataset with `./scripts/build.sh` (later changes are not included) |

`pg_dump` reads from one consistent snapshot, so a backup taken while desks are checking items out is still internally consistent. The `--no-owner --no-privileges` options let the dump restore under any role, on RDS or on a laptop.

## Recovery objectives

| Incident | Recovery path | Data loss (RPO) | Time to recover (RTO) |
| --- | --- | --- | --- |
| Rows deleted or changed by mistake | Playbook A: restore the dump into a staging database and copy back only the affected rows | Changes since the last dump to the affected rows; other work is kept | Minutes (2 s for 52,277 loans in the drill) |
| Table dropped or whole database damaged | Playbook B: full `pg_restore` | Since the last dump (≤ 24 h nightly) | Minutes (1 s locally for the 2.3 MB dump) |
| Need the state at an exact moment, or the instance is unusable | Playbook C: RDS point-in-time restore to a new instance | About 5 minutes | About 15–30 minutes while RDS creates the instance |
| AWS account or region unavailable | Playbook D: restore the S3 or local dump to any PostgreSQL server | Since the last offsite copy | Under an hour |

## Scripts

| Script | Purpose |
| --- | --- |
| [scripts/backup.sh](../scripts/backup.sh) | Writes `backups/queryme_library_<UTC time>.dump` and `.manifest`. Checks that `pg_dump` is at least the server's major version, confirms the archive is readable, and keeps the newest `KEEP` backups (default 7). |
| [scripts/restore.sh](../scripts/restore.sh) | Checks the SHA-256, creates the target database, runs a parallel `pg_restore --clean --if-exists`, then verifies the result. It restores into `queryme_library_restore` by default and refuses to overwrite the live database unless `FORCE=yes` is set. |
| [scripts/verify_backup.sh](../scripts/verify_backup.sh) | Recomputes [fingerprint.sql](../sql/backup/fingerprint.sql) on a database: 8 row counts, 8 table checksums, 4 identity sequence values, plus the views, functions and index count. All 23 must match the manifest. |
| [scripts/recovery_drill.sh](../scripts/recovery_drill.sh) | Runs the drill below on two scratch databases and writes the evidence file. The live database is only read. |

## Recovery drill results

The drill backed up `queryme_library` (2.3 MB compressed, 1 s), restored it into a scratch database and verified all 23 fingerprint checks. It then simulated two disasters.

**Scenario 1, catastrophic loss.** All 100,600 loans were truncated, all 15,282 book rows deleted, every copy marked lost, and the overdue view dropped. The verifier flagged the damage, with six mismatches covering row counts, checksums and the missing view. A full restore brought the database back in about 1 second, and all 23 checks matched again.

**Scenario 2, accidental DELETE while work continues.** After the backup, a desk recorded a new loan. Then `DELETE FROM loan WHERE checkout_date < CURRENT_DATE - 365` removed 52,277 loans by mistake. Restoring the whole database would also have erased the new loan. Instead, the backup was restored into a staging database and only the deleted rows were copied back. All 52,277 loans returned with their original IDs, and the new loan was kept, giving 100,601 loans. The database still had no duplicate open loans and no impossible dates.

## Recovery playbooks

Run the commands from the repository root, with the connection set up as in [Connect to RDS](#connect-to-rds).

**A. Recover rows deleted or changed by mistake**

```sh
./scripts/restore.sh backups/queryme_library_<time>.dump queryme_library_restore
# Copy back only the lost rows (use the same WHERE clause as the mistaken statement):
psql -d queryme_library_restore -c "\copy (SELECT * FROM loan WHERE <condition>) TO STDOUT" \
  | psql -d queryme_library -c "\copy loan FROM STDIN"
psql -d postgres -c "DROP DATABASE queryme_library_restore"
```

**B. Full restore after a dropped table or a damaged database**

```sh
./scripts/restore.sh backups/queryme_library_<time>.dump queryme_library_restore   # restore and verify on the side first
FORCE=yes ./scripts/restore.sh backups/queryme_library_<time>.dump queryme_library # then replace the live database
```

**C. RDS point-in-time restore** (needs AWS CLI access to the account)

```sh
aws rds describe-db-instances --db-instance-identifier queryme-library \
  --query "DBInstances[0].[BackupRetentionPeriod,LatestRestorableTime]"
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier queryme-library \
  --target-db-instance-identifier queryme-library-pitr \
  --restore-time 2026-12-01T18:30:00Z
```

RDS always restores to a new instance. Check it with `./scripts/run_tests.sh` against the new endpoint, then point the team at it. Before the demo, take a manual snapshot:

```sh
aws rds create-db-snapshot --db-instance-identifier queryme-library \
  --db-snapshot-identifier queryme-before-demo-$(date +%Y%m%d)
```

**D. Rebuild elsewhere.** Install PostgreSQL at the same or a newer major version, then run `aws s3 cp s3://<bucket>/queryme/<file>.dump backups/` and `./scripts/restore.sh backups/<file>.dump queryme_library`. If no dump survives, `./scripts/build.sh` recreates the original seeded dataset from Git.

## Connect to RDS

```sh
curl -o "$HOME/rds-global-bundle.pem" https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
export PGHOST=queryme-library.cnkg0qwg2smj.us-west-1.rds.amazonaws.com PGPORT=5432
export PGDATABASE=queryme_library PGUSER=<your role>
export PGSSLMODE=verify-full PGSSLROOTCERT="$HOME/rds-global-bundle.pem"
# Keep the password out of scripts and Git: store it once in ~/.pgpass
echo "$PGHOST:5432:*:$PGUSER:<your password>" >> ~/.pgpass && chmod 600 ~/.pgpass
psql -c "SHOW server_version"     # pg_dump must be this major version or newer
```

## Schedule and offsite copies

```sh
# crontab -e : nightly backup at 02:15, then copy to S3 (bucket with versioning and SSE encryption)
15 2 * * * cd $HOME/queryme && . $HOME/.queryme_env && ./scripts/backup.sh >> backups/backup.log 2>&1 && aws s3 sync backups/ s3://<bucket>/queryme/ --exclude "*.log"
```

Run `./scripts/recovery_drill.sh` against a disposable server once a month, and after any schema change. A backup that has never been restored is not a backup.

## Security

The dumps contain patron names and email addresses. `backups/`, `*.dump` and `*.pem` are git-ignored, so backups never reach GitHub. Offsite copies go to a private S3 bucket with server-side encryption. Passwords come from `~/.pgpass` or the environment and never appear in scripts.
