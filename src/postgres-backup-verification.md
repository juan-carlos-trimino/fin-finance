# PostgreSQL Backup Verification Guide (`finances` Namespace)

This guide covers how to confirm that scheduled or manual backups created by `fin-postgres-cronjob-backup` on `postgres-backup-pvc` completed properly and contain valid, restorable data.

---

## 1. Check CronJob, Job, and PVC Status

Verify that the scheduled `CronJob` is active, its recent `Job` finished with `1/1` completions, and `postgres-backup-pvc` is `Bound`:

```bash
kubectl get cronjob,jobs,pods,pvc -n finances
```

Expected indicators:
* **CronJob (`fin-postgres-cronjob-backup`):** `SUSPEND` is `False`, and `LAST SCHEDULE` updates after each `04:00` run.
* **Pod:** Shows `0/1 Completed` with `0` restarts.
* **PVC (`postgres-backup-pvc`):** Status is `Bound`.

---

## 2. Inspect Backup Pod Logs

Check the stdout logs from the most recent backup pod to confirm it connected to `fin-postgres-replica-headless`, exported global roles, dumped every expected database, and pruned expired folders:

```bash
kubectl logs -l cron-job=fin-postgres-cronjob-backup -n finances --tail=50
```

*(For a manual test job, run `kubectl logs job/<job-name> -n finances`.)*

Verify the log output shows:
1. Connection target: `fin-postgres-replica-headless`
2. Global roles exported (`globals.sql`)
3. Each expected database backed up (`finances` plus any per-user databases)
4. Retention cleanup completed without errors
5. Final confirmation line: `Backup completed successfully at /postgresbackup/<TIMESTAMP>`

---

## 3. Mount `postgres-backup-pvc` to Verify Files & Archive Integrity

Spin up a temporary inspector pod running as `UID/GID 2999` (`fsGroup: 2999`) to inspect the generated files on `postgres-backup-pvc` and validate archive headers with `pg_restore -l` (without modifying any live database):

```bash
kubectl run pvc-inspector --rm -it --restart=Never -n finances \
  --image=postgres:18.7-trixie \
  --overrides='{
    "spec": {
      "securityContext": {
        "runAsUser": 2999,
        "runAsGroup": 2999,
        "fsGroup": 2999
      },
      "containers": [{
        "name": "inspector",
        "image": "postgres:18.7-trixie",
        "command": ["/bin/bash"],
        "volumeMounts": [{
          "name": "backup",
          "mountPath": "/postgresbackup",
          "readOnly": true
        }]
      }],
      "volumes": [{
        "name": "backup",
        "persistentVolumeClaim": {
          "claimName": "postgres-backup-pvc"
        }
      }]
    }
  }'
```

Once inside the inspector shell, run:

```bash
# 1. Confirm timestamped backup folders exist and files are non-empty (> 0 bytes)
ls -lh /postgresbackup/
ls -lh /postgresbackup/<TIMESTAMP>/

# 2. Verify globals.sql contains expected roles (admin_role, admin_user, per-user roles)
head -n 30 /postgresbackup/<TIMESTAMP>/globals.sql

# 3. Validate custom archive (-Fc) table of contents and integrity
pg_restore -l /postgresbackup/<TIMESTAMP>/finances.dump

# 4. Exit the inspector pod (automatically deletes the pod via --rm)
exit
```

---

## 4. Optional: Test a Non-Destructive Restore into a Scratch Database

To verify end-to-end recoverability without touching `finances` or any user database:

```bash
# 1. Create a temporary scratch database on the primary instance
kubectl exec -it fin-postgres-master-0 -n finances -- \
  psql -U postgres -c "CREATE DATABASE backup_verify_tmp OWNER admin_user;"

# 2. Restore a dump into the scratch database from the inspector pod
pg_restore -h fin-postgres-master-headless -U postgres -d backup_verify_tmp \
  --no-owner --role=admin_user /postgresbackup/<TIMESTAMP>/finances.dump

# 3. Spot-check tables and row counts
psql -h fin-postgres-master-headless -U postgres -d backup_verify_tmp -c "\dt"

# 4. Drop the scratch database once verified
psql -h fin-postgres-master-headless -U postgres -d postgres \
  -c "DROP DATABASE backup_verify_tmp;"
```
