# PostgreSQL Backup & Cluster Operations Runbook (`finances` Namespace)

This runbook documents the operational procedures, recovery commands, cluster health checks, failover steps, and script configuration references for the PostgreSQL deployment and backups stored on `postgres-backup-pvc` (`ReadWriteOnce`) in the `finances` namespace.

> **Note:** Full script implementations live in their respective `.sh` files (`verify-backup.sh`, `test-restore.sh`, and `download-backup.sh`) so they remain the single source of truth. Each backup section below documents usage and the configurable variables at the top of each script.

---

## Architecture & Safety Rules

* **Namespace:** `finances`
* **Backup PVC:** `postgres-backup-pvc` (`ReadWriteOnce` OCI Block Volume)
* **Scheduled CronJob:** Runs daily at `04:00 UTC` (`concurrencyPolicy: Forbid`)
* **Backup Inspector Image & Security Context:** `docker.io/library/postgres:18.7-trixie` running as `2999:2999` (`fsGroup: 2999`)
* **Database Pods & Primary Host:** `fin-postgres-master-0` (writable primary via `fin-postgres-master-headless`), `fin-postgres-replica-0` (standby replica)
* **Directory Layout:** `/postgresbackup/<YYYYMMDD_HHMMSS>/` containing `globals.sql` and per-database `.dump` archives (e.g., `finances.dump`)

> **Critical `ReadWriteOnce` Constraint:** Because `postgres-backup-pvc` uses `ReadWriteOnce` access mode, only **one** pod on a single node can mount it at a time. Never run backup inspection or restore scripts while the `04:00 UTC` backup CronJob is active, and ensure `pvc-inspector` is deleted immediately after use.

---

## Pre-Flight Check

Before running any backup script or manual PVC restore below, confirm no backup `Job` pod is currently active and no leftover `pvc-inspector` pod exists:

```bash
kubectl get pods -n finances -l job-name
kubectl get pod pvc-inspector -n finances --ignore-not-found
```

Ensure all helper scripts are executable:

```bash
chmod +x ./verify-backup.sh ./test-restore.sh ./download-backup.sh
```

---

## 1. Structural Backup Verification (`postgres-backup-verification.sh`)

Spins up a read-only `pvc-inspector` pod, checks that `globals.sql` is non-empty, runs `pg_restore -l` on every `.dump` file in the target folder to validate archive headers and table of contents, and deletes the pod on exit via an `EXIT` trap.

### Usage

```bash
# Verify the latest backup folder
./postgres-backup-verification.sh

# Verify a specific timestamped backup folder
./postgres-backup-verification.sh 20261216_040044
```

### Configurable Variables (`postgres-backup-verification.sh`)

```bash
NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
TARGET_DIR="${1:-}" # Pass a timestamp folder (e.g. 20261216_040044) as $1, or leave blank for latest
```

* **`TARGET_DIR`:** Passed via the first CLI argument (`$1`); defaults to the newest `20*` directory in `/postgresbackup`.
* **`NAMESPACE` / `PVC_NAME` / `IMAGE`:** Update only if the namespace, PVC name, or PostgreSQL image tag changes.

---

## 2. End-to-End Scratch Restore Test (`postgres-test-restore.sh`)

Creates an isolated scratch database (`finances_restore_test`) on `fin-postgres-master-headless`, restores a `.dump` archive into it with `--no-owner --exit-on-error`, lists restored tables (`\dt *.*`), and drops the scratch database and deletes `pvc-inspector` on exit via an `EXIT` trap.

### Usage

```bash
# Test-restore the latest backup folder
./postgres-test-restore.sh

# Test-restore a specific timestamped backup folder
./postgres-test-restore.sh 20261216_040044
```

### Configurable Variables (`postgres-test-restore.sh`)

```bash
NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
PG_HOST="fin-postgres-master-headless"
PG_USER="postgres"
DB_DUMP_NAME="finances.dump"
SCRATCH_DB="finances_restore_test"
TARGET_DIR="${1:-}" # Pass a timestamp folder as $1, or leave blank for latest
```

* **`PG_HOST`:** Must point to the writable primary service (`fin-postgres-master-headless`), never the read-only replica.
* **`PG_USER`:** Superuser role used to create/drop the scratch database and execute `pg_restore` (e.g., `postgres` or `admin_user`).
* **`DB_DUMP_NAME`:** Change from `finances.dump` to `<username>.dump` when testing an individual user database dump.
* **`SCRATCH_DB`:** Temporary database name created and dropped during the test; ensure it never collides with a live database name.

---

## 3. Production & Per-User Restore Guide (`psql` & `pg_restore`)

> **Execution Context:** Run these commands from inside an interactive `pvc-inspector` pod with `postgres-backup-pvc` mounted read-only at `/postgresbackup`, and always target the writable primary (`fin-postgres-master-headless`).

### Step A: Start an Interactive Inspector Pod

```bash
kubectl run pvc-inspector --restart=Never -n finances \
  --image=docker.io/library/postgres:18.7-trixie \
  --overrides='{
    "spec": {
      "securityContext": { "runAsUser": 2999, "runAsGroup": 2999, "fsGroup": 2999 },
      "containers": [{
        "name": "inspector",
        "image": "docker.io/library/postgres:18.7-trixie",
        "imagePullPolicy": "IfNotPresent",
        "command": ["/bin/sh", "-c", "sleep 3600"],
        "volumeMounts": [{ "name": "backup", "mountPath": "/postgresbackup", "readOnly": true }]
      }],
      "volumes": [{ "name": "backup", "persistentVolumeClaim": { "claimName": "postgres-backup-pvc" } }]
    }
  }'

kubectl wait --for=condition=Ready pod/pvc-inspector -n finances --timeout=60s
kubectl exec -it -n finances pvc-inspector -- /bin/bash
```

### Step B: Restore Global Roles & Permissions (`globals.sql`)

Run this **first** when recovering onto a fresh cluster or replacing an accidentally dropped role so role ownership and permissions exist before restoring any `.dump` file:

```bash
psql -h fin-postgres-master-headless -U postgres -d postgres \
  -f /postgresbackup/<TIMESTAMP>/globals.sql
```

*(Note: If `postgres`, `admin_role`, or `admin_user` already exist on the target server, `psql` prints harmless `role "..." already exists` notices and continues applying the remaining roles and grants.)*

### Step C: Restore a Single User's Database (`<user_db>.dump`)

* **Option 1 — Restore into a New / Empty Database:**

```bash
# 1. Create the empty database
psql -h fin-postgres-master-headless -U postgres -d postgres \
  -c "CREATE DATABASE <user_db> OWNER admin_user;"

# 2. Restore the custom-format dump (-Fc)
pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
  --no-owner --role=admin_user \
  /postgresbackup/<TIMESTAMP>/<user_db>.dump
```

* **Option 2 — Overwrite an Existing Database In-Place:**

```bash
pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
  --clean --if-exists --no-owner --role=admin_user \
  /postgresbackup/<TIMESTAMP>/<user_db>.dump
```

*(Ensure no active application sessions hold locks on `<user_db>` during an in-place `--clean` restore.)*

### Step D: Useful `pg_restore` Flags & Cleanup

* **Inspect dump contents without modifying the database (dry run):**
  ```bash
  pg_restore -l /postgresbackup/<TIMESTAMP>/<user_db>.dump
  ```
* **Restore a single table from a dump:**
  ```bash
  pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
    --data-only -t <table_name> \
    /postgresbackup/<TIMESTAMP>/<user_db>.dump
  ```
* **Speed up large restores with parallel workers (`-j`):**
  ```bash
  pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
    -j 2 --no-owner --role=admin_user \
    /postgresbackup/<TIMESTAMP>/<user_db>.dump
  ```
* **Exit & delete `pvc-inspector` when finished (Required):**
  ```bash
  exit
  kubectl delete pod pvc-inspector -n finances --ignore-not-found
  ```

---

## 4. Download Backups to Local Machine (`postgres-backup-localmachine.sh`)

Checks that no backup job is actively running, mounts `postgres-backup-pvc` read-only via `pvc-inspector`, copies the requested backup directory (or all backups) to your local workstation with `kubectl cp`, and deletes `pvc-inspector` on exit via an `EXIT` trap.

### Usage

```bash
# Download latest backup folder into current directory (.)
./postgres-backup-localmachine.sh

# Download a specific backup folder into current directory (.)
./postgres-backup-localmachine.sh 20261216_040044

# Download a specific backup folder into ./backups-local
./postgres-backup-localmachine.sh 20261216_040044 ./backups-local

# Download all backup folders from the PVC into ./backups-local
./postgres-backup-localmachine.sh all ./backups-local
```

### Configurable Variables (`postgres-backup-localmachine.sh`)

```bash
NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
POD_NAME="pvc-inspector"
TARGET="${1:-latest}" # "latest", a timestamp folder (e.g. 20261216_040044), or "all"
DEST_DIR="${2:-.}"    # Local destination directory (defaults to current working directory)
```

* **`TARGET` (`$1`):** Accepts `latest` (default), an exact directory name in `/postgresbackup`, or `all` to download the entire `/postgresbackup` tree.
* **`DEST_DIR` (`$2`):** Local path where files are copied (created automatically if it does not exist).

---

## 5. Cluster Health, Failover & Direct Pod Operations

### 5.1 Check Primary Installation (`fin-postgres-master-0`)

```bash
# Check pods, services, StatefulSets, and PVCs
kubectl get all,pvc -n finances

# Check initialization and database logs (replace init container name if needed)
kubectl logs fin-postgres-master-0 -c init-postgres-master -n finances
kubectl logs fin-postgres-master-0 -n finances
kubectl describe pod fin-postgres-master-0 -n finances

# Open a shell inside the primary pod
kubectl exec -it fin-postgres-master-0 -n finances -- /bin/bash

# Connect to PostgreSQL as superuser (or admin_user)
psql -U postgres -d finances

# List roles and replication status
\du
SELECT client_addr, state, sync_state FROM pg_stat_replication;

# Test write access
CREATE TABLE health_check (id serial PRIMARY KEY, created_at timestamptz DEFAULT now());
\dt
DROP TABLE health_check;
\q

# Verify data and archive directories inside the container
ls -la /postgresdata/pgdata
ls -la /postgresarchive
```

### 5.2 Check Standby Replica (`fin-postgres-replica-0`)

```bash
# Check initialization and replica logs
kubectl logs fin-postgres-replica-0 -c init-postgres-replica -n finances
kubectl logs fin-postgres-replica-0 -n finances
kubectl describe pod fin-postgres-replica-0 -n finances

# Open a shell and connect to PostgreSQL
kubectl exec -it fin-postgres-replica-0 -n finances -- /bin/bash
psql -U postgres -d finances

# Confirm replica is in recovery mode (returns 't') and rejects writes
SELECT pg_is_in_recovery();
CREATE TABLE should_fail (id int);
# Expected: ERROR: cannot execute CREATE TABLE in a read-only transaction

\q
ls -la /postgresdata/pgdata
```

### 5.3 Simulate Failover & Promote Replica to Primary

```bash
# 1. Scale down the primary StatefulSet to simulate an outage (do NOT delete the StatefulSet)
kubectl scale sts fin-postgres-master --replicas=0 -n finances

# 2. Verify replication disconnect in replica logs
kubectl logs fin-postgres-replica-0 -n finances

# 3. Promote fin-postgres-replica-0 directly via SQL (runs as UID 999 automatically)
kubectl exec -it fin-postgres-replica-0 -n finances -- psql -U postgres -c "SELECT pg_promote();"

# (Alternative from inside the container shell as UID 999:)
# pg_ctl -D /postgresdata/pgdata promote

# 4. Confirm the promoted instance now accepts writes (pg_is_in_recovery returns 'f')
kubectl exec -it fin-postgres-replica-0 -n finances -- psql -U postgres -d finances -c "SELECT pg_is_in_recovery();"
```

### 5.4 Reconfigure Promoted Replica & Restore Standby Topology (Terraform)

1. **In Terraform (`fin-PostgresReplica`):** Update `STANDBY_MODE = "off"` and clear the primary host target so the promoted node stays primary across pod restarts, then run `terraform apply`.
2. **Provision a New Standby Replica:** Deploy a replacement standby instance with `STANDBY_MODE = "on"` and `PGHOST` pointing to the new primary's headless service, then run `terraform apply`.
3. **Or to Return to Original Topology After Testing:** Scale `fin-postgres-master` back to `1` (re-initializing its data directory as a standby first if split-brain writes occurred) and reset `fin-PostgresReplica` to `STANDBY_MODE = "on"`.

### 5.5 Direct Pod `pg_dump` & `pg_restore` Commands (Ad-Hoc)

> **Important:**
> * Never pass `-t` (TTY) when redirecting binary/custom dump stdout (`>`), or terminal line-ending translation (`\n` -> `\r\n`) will corrupt the `.dump` archive.
> * Use `pg_restore` for custom-format `.dump` files (`-Fc`), and `psql -f` for plain-text `.sql` files.

#### Dump Directly from Pod to Local Machine

```bash
# Custom compressed archive (.dump) — recommended
kubectl exec -i fin-postgres-master-0 -n finances -- \
  pg_dump -U postgres -Fc finances > finances.dump

# Global roles and permissions (.sql)
kubectl exec -i fin-postgres-master-0 -n finances -- \
  pg_dumpall -U postgres --globals-only > globals.sql
```

#### Copy Local Dump to Pod & Restore

```bash
# 1. Copy local archive into the pod's writable /tmp directory
kubectl cp finances.dump finances/fin-postgres-master-0:/tmp/finances.dump

# 2. Restore into an existing database (clean overwrite)
kubectl exec -it fin-postgres-master-0 -n finances -- \
  pg_restore -U postgres -d finances --clean --if-exists --no-owner --role=admin_user /tmp/finances.dump

# 3. Clean up the temporary file inside the pod
kubectl exec -it fin-postgres-master-0 -n finances -- rm -f /tmp/finances.dump
```

---

## Troubleshooting

* **Backup CronJob pod stuck in `ContainerCreating` (`Multi-Attach error`):**
  A previous `pvc-inspector` pod is still attached to `postgres-backup-pvc`. Delete it manually so the block volume detaches and mounts onto the CronJob node:
  ```bash
  kubectl delete pod pvc-inspector -n finances --ignore-not-found
  ```
* **`psql` / `pg_restore` password prompt or authentication error:**
  Inject `PGPASSWORD` from your PostgreSQL credentials Kubernetes Secret into the `pvc-inspector` container's `env` array using `valueFrom.secretKeyRef`, or export `PGPASSWORD` inside an interactive `pvc-inspector` shell before running `psql` or `pg_restore`.
