# PostgreSQL Backup Operations Runbook (`finances` Namespace)

This runbook consolidates the operational procedures and helper scripts for **verifying**, **test-restoring**, and **downloading** PostgreSQL backups stored on the `postgres-backup-pvc` (`ReadWriteOnce`) volume in the `finances` namespace.

---

## Architecture & Safety Rules

* **Namespace:** `finances`
* **Backup PVC:** `postgres-backup-pvc` (`ReadWriteOnce` OCI Block Volume)
* **Scheduled CronJob:** Runs daily at `04:00 UTC` (`concurrencyPolicy: Forbid`)
* **Container Image & Security Context:** `docker.io/library/postgres:18.7-trixie` running as `2999:2999` (`fsGroup: 2999`)
* **Pods:** fin-postgres-master-0 (primary), fin-postgres-replica-0 (standby replica)
* **Directory Layout:** `/postgresbackup/<YYYYMMDD_HHMMSS>/` containing `globals.sql` and per-database `.dump` archives (e.g., `finances.dump`)

> **Critical `ReadWriteOnce` Constraint:** Because `postgres-backup-pvc` uses `ReadWriteOnce` access mode, only **one** pod on a single node can mount it at a time. Never run these scripts while the `04:00 UTC` backup CronJob is active, and always rely on the scripts' `EXIT` cleanup traps so `pvc-inspector` is deleted immediately upon completion or error.

---

## Pre-Flight Check

Before running any script below, confirm no backup `Job` pod is currently active and no leftover `pvc-inspector` pod exists:

```bash
kubectl get pods -n finances -l job-name
kubectl get pod pvc-inspector -n finances --ignore-not-found
```

Make all three helper scripts executable once saved:

```bash
chmod +x ./verify-backup.sh ./test-restore.sh ./download-backup.sh
```

---

## 1. Structural Backup Verification (`verify-backup.sh`)

Spins up a read-only `pvc-inspector` pod, checks that `globals.sql` is non-empty, runs `pg_restore -l` on every `.dump` file in the target folder to validate archive headers and table of contents, and automatically deletes the pod on exit.

### Usage

```bash
# Verify the latest backup folder
./verify-backup.sh

# Verify a specific timestamped backup folder
./verify-backup.sh 20261216_040044
```

### Script (`verify-backup.sh`)

```bash
#!/bin/bash
set -euo pipefail

# ./verify-backup.sh
# Or target a specific backup folder:
# ./verify-backup.sh 20261216_040044

NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
TARGET_DIR="${1:-}" # Optional: pass e.g. 20261216_040044, or leave blank for latest

# Always delete the inspector pod when the script exits (even on failure or Ctrl+C)
cleanup() {
  kubectl delete pod pvc-inspector -n "${NAMESPACE}" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT

# JSON strings cannot contain unescaped literal newlines.
OVERRIDES=$(cat <<EOF
{
  "spec": {
    "securityContext": { "runAsUser": 2999, "runAsGroup": 2999, "fsGroup": 2999 },
    "containers": [{
      "name": "inspector",
      "image": "${IMAGE}",
      "imagePullPolicy": "IfNotPresent",
      "env": [{ "name": "TARGET_DIR", "value": "${TARGET_DIR}" }],
      "command": ["/bin/bash", "-c", "set -euo pipefail; shopt -s nullglob; DIR=\${TARGET_DIR:-\$(ls -1d /postgresbackup/20* | sort | tail -n 1 | xargs basename)}; FULL_PATH=/postgresbackup/\$DIR; echo \"=== Checking backup: \$FULL_PATH ===\"; ls -lh \"\$FULL_PATH\"; test -s \"\$FULL_PATH/globals.sql\" && echo \"[OK] globals.sql is non-empty\"; DUMPS=(\"\$FULL_PATH\"/*.dump); if [ \${#DUMPS[@]} -eq 0 ]; then echo \"[WARN] No .dump files found in \$FULL_PATH\"; exit 1; fi; for f in \"\${DUMPS[@]}\"; do pg_restore -l \"\$f\" > /dev/null && echo \"[OK] Valid archive: \$(basename \"\$f\")\"; done"],
      "volumeMounts": [{ "name": "backup", "mountPath": "/postgresbackup", "readOnly": true }]
    }],
    "volumes": [{ "name": "backup", "persistentVolumeClaim": { "claimName": "${PVC_NAME}" } }]
  }
}
EOF
)

# Clear any leftover pod from a previous interrupted run before starting
cleanup

kubectl run pvc-inspector --restart=Never -n "${NAMESPACE}" \
  --image="${IMAGE}" \
  --overrides="${OVERRIDES}"

kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/pvc-inspector -n "${NAMESPACE}" --timeout=3m
kubectl logs pod/pvc-inspector -n "${NAMESPACE}"
```

---

## 2. End-to-End Scratch Restore Test (`test-restore.sh`)

Creates an isolated scratch database (`finances_restore_test`) on `fin-postgres-master`, restores `finances.dump` into it with `--no-owner --exit-on-error`, lists restored tables (`\dt *.*`), and automatically drops the scratch database and deletes `pvc-inspector` on exit.

> **Configuration Note:** Update `PG_HOST` and `PG_USER` at the top of the script if your primary service name or superuser differs.

### Usage

```bash
# Test-restore the latest backup folder
./test-restore.sh

# Test-restore a specific timestamped backup folder
./test-restore.sh 20261216_040044
```

### Script (`test-restore.sh`)

```bash
#!/bin/bash
set -euo pipefail

# ./test-restore.sh
# Or target a specific backup folder:
# ./test-restore.sh 20261216_040044

NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
PG_HOST="fin-postgres-master"
PG_USER="postgres"
DB_DUMP_NAME="finances.dump"
SCRATCH_DB="finances_restore_test"
TARGET_DIR="${1:-}" # Optional: leave blank for latest folder

# Always drop the scratch DB and delete the inspector pod on exit (even on failure or Ctrl+C)
cleanup() {
  echo "=== Cleaning up scratch database and inspector pod ==="
  kubectl exec -n "${NAMESPACE}" pvc-inspector -- \
    psql -h "${PG_HOST}" -U "${PG_USER}" -c "DROP DATABASE IF EXISTS ${SCRATCH_DB};" >/dev/null 2>&1 || true
  kubectl delete pod pvc-inspector -n "${NAMESPACE}" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Clear any leftover resources from a previous interrupted run
kubectl delete pod pvc-inspector -n "${NAMESPACE}" --ignore-not-found >/dev/null 2>&1 || true

OVERRIDES=$(cat <<EOF
{
  "spec": {
    "securityContext": { "runAsUser": 2999, "runAsGroup": 2999, "fsGroup": 2999 },
    "containers": [{
      "name": "inspector",
      "image": "${IMAGE}",
      "imagePullPolicy": "IfNotPresent",
      "command": ["/bin/sh", "-c", "sleep 3600"],
      "volumeMounts": [{ "name": "backup", "mountPath": "/postgresbackup", "readOnly": true }]
    }],
    "volumes": [{ "name": "backup", "persistentVolumeClaim": { "claimName": "${PVC_NAME}" } }]
  }
}
EOF
)

echo "=== Starting temporary inspector pod ==="
kubectl run pvc-inspector --restart=Never -n "${NAMESPACE}" \
  --image="${IMAGE}" \
  --overrides="${OVERRIDES}"

kubectl wait --for=condition=Ready pod/pvc-inspector -n "${NAMESPACE}" --timeout=60s

# Resolve latest directory if TARGET_DIR wasn't provided
if [ -z "${TARGET_DIR}" ]; then
  TARGET_DIR=$(kubectl exec -n "${NAMESPACE}" pvc-inspector -- \
    sh -c 'ls -1d /postgresbackup/20* | sort | tail -n 1 | xargs basename')
fi

DUMP_PATH="/postgresbackup/${TARGET_DIR}/${DB_DUMP_NAME}"
echo "=== Testing restore from: ${DUMP_PATH} ==="

# 1. Create clean scratch database
kubectl exec -n "${NAMESPACE}" pvc-inspector -- \
  psql -h "${PG_HOST}" -U "${PG_USER}" -c "DROP DATABASE IF EXISTS ${SCRATCH_DB};"
kubectl exec -n "${NAMESPACE}" pvc-inspector -- \
  psql -h "${PG_HOST}" -U "${PG_USER}" -c "CREATE DATABASE ${SCRATCH_DB};"

# 2. Run pg_restore (--exit-on-error fails immediately if any SQL statement errors)
kubectl exec -n "${NAMESPACE}" pvc-inspector -- \
  pg_restore -h "${PG_HOST}" -U "${PG_USER}" -d "${SCRATCH_DB}" \
  --no-owner --exit-on-error "${DUMP_PATH}"

# 3. Verify restored objects
echo "=== Restored tables in ${SCRATCH_DB} ==="
kubectl exec -n "${NAMESPACE}" pvc-inspector -- \
  psql -h "${PG_HOST}" -U "${PG_USER}" -d "${SCRATCH_DB}" -c "\dt *.*"

echo "[OK] Test restore of ${DUMP_PATH} completed cleanly!"
```

---

## 3. Download Backups to Local Machine (`download-backup.sh`)

Verifies no backup job is actively running, mounts `postgres-backup-pvc` read-only via `pvc-inspector`, copies the requested backup directory (or all backups) to your local workstation with `kubectl cp`, and deletes `pvc-inspector` on exit.

### Usage

```bash
# Download latest backup folder into current directory (.)
./download-backup.sh

# Download a specific backup folder into current directory (.)
./download-backup.sh 20261216_040044

# Download a specific backup folder into ./backups-local
./download-backup.sh 20261216_040044 ./backups-local

# Download all backup folders from the PVC into ./backups-local
./download-backup.sh all ./backups-local
```

### Script (`download-backup.sh`)

```bash
#!/bin/bash
set -euo pipefail

# Download PostgreSQL backups from postgres-backup-pvc to the local machine.
# Usage:
#   ./download-backup.sh                         # Downloads latest backup folder into current directory (.)
#   ./download-backup.sh 20261216_040044         # Downloads specific backup folder into current directory (.)
#   ./download-backup.sh 20261216_040044 ./out   # Downloads specific backup folder into ./out
#   ./download-backup.sh latest ./out            # Downloads latest backup folder into ./out
#   ./download-backup.sh all ./out               # Downloads entire /postgresbackup directory into ./out

NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
POD_NAME="pvc-inspector"
TARGET="${1:-latest}"
DEST_DIR="${2:-.}"

cleanup() {
  kubectl delete pod "${POD_NAME}" -n "${NAMESPACE}" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Check that no active backup job is holding the ReadWriteOnce PVC
ACTIVE_JOBS=$(kubectl get pods -n "${NAMESPACE}" -l job-name --field-selector=status.phase=Running -o name 2>/dev/null || true)
if [ -n "${ACTIVE_JOBS}" ]; then
  echo "[ERROR] An active backup job is currently running (${ACTIVE_JOBS}). Wait until it completes before downloading." >&2
  exit 1
fi

# Clear any leftover inspector pod from an interrupted run
cleanup

OVERRIDES=$(cat <<EOF
{
  "spec": {
    "securityContext": { "runAsUser": 2999, "runAsGroup": 2999, "fsGroup": 2999 },
    "containers": [{
      "name": "inspector",
      "image": "${IMAGE}",
      "imagePullPolicy": "IfNotPresent",
      "command": ["/bin/sh", "-c", "sleep 3600"],
      "volumeMounts": [{ "name": "backup", "mountPath": "/postgresbackup", "readOnly": true }]
    }],
    "volumes": [{ "name": "backup", "persistentVolumeClaim": { "claimName": "${PVC_NAME}" } }]
  }
}
EOF
)

echo "=== Starting temporary ${POD_NAME} pod ==="
kubectl run "${POD_NAME}" --restart=Never -n "${NAMESPACE}" \
  --image="${IMAGE}" \
  --overrides="${OVERRIDES}" >/dev/null

kubectl wait --for=condition=Ready "pod/${POD_NAME}" -n "${NAMESPACE}" --timeout=60s >/dev/null

mkdir -p "${DEST_DIR}"

if [ "${TARGET}" = "all" ]; then
  LOCAL_PATH="${DEST_DIR%/}/postgresbackup"
  echo "=== Downloading all backups to ${LOCAL_PATH} ==="
  kubectl cp "${NAMESPACE}/${POD_NAME}:/postgresbackup" "${LOCAL_PATH}"
else
  if [ "${TARGET}" = "latest" ]; then
    TARGET=$(kubectl exec -n "${NAMESPACE}" "${POD_NAME}" -- \
      sh -c 'ls -1d /postgresbackup/20* 2>/dev/null | sort | tail -n 1 | xargs -r basename')
    if [ -z "${TARGET}" ]; then
      echo "[ERROR] No backup directories found in /postgresbackup." >&2
      exit 1
    fi
  else
    # Verify requested folder exists on the PVC
    if ! kubectl exec -n "${NAMESPACE}" "${POD_NAME}" -- test -d "/postgresbackup/${TARGET}"; then
      echo "[ERROR] Backup directory '/postgresbackup/${TARGET}' does not exist." >&2
      echo "Available backups:" >&2
      kubectl exec -n "${NAMESPACE}" "${POD_NAME}" -- ls -1 /postgresbackup >&2
      exit 1
    fi
  fi

  LOCAL_PATH="${DEST_DIR%/}/${TARGET}"
  echo "=== Downloading backup '${TARGET}' to ${LOCAL_PATH} ==="
  kubectl cp "${NAMESPACE}/${POD_NAME}:/postgresbackup/${TARGET}" "${LOCAL_PATH}"
fi

echo "=== Download complete ==="
ls -lh "${LOCAL_PATH}"
```

---

## Troubleshooting

* **Backup CronJob pod stuck in `ContainerCreating` (`Multi-Attach error`):**
  A previous `pvc-inspector` pod is still attached to `postgres-backup-pvc`. Delete it manually so the block volume detaches and mounts onto the CronJob node:
  ```bash
  kubectl delete pod pvc-inspector -n finances --ignore-not-found
  ```
* **`psql` / `pg_restore` password prompt or authentication error during `test-restore.sh`:**
  Inject `PGPASSWORD` from your PostgreSQL credentials Kubernetes Secret into the `pvc-inspector` container's `env` array in `OVERRIDES` using `valueFrom.secretKeyRef`.

---

### 1. Check Primary Installation (`fin-postgres-master-0`)

```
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

---

### 2. Check Standby Replica (`fin-postgres-replica-0`)

```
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

---

### 3. Simulate Failover & Promote Replica to Primary

```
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

---

### 4. Reconfigure Promoted Replica & Restore Standby Topology (Terraform)

   1. **In Terraform (`fin-PostgresReplica`):** Update `STANDBY_MODE = "off"` and clear the primary host target so the promoted node stays primary across pod restarts, then run `terraform apply`.
   2. **Provision a New Standby Replica:** Deploy a replacement standby instance with `STANDBY_MODE = "on"` and `PGHOST` pointing to the new primary's headless service, then run `terraform apply`.
   3. **Or to Return to Original Topology After Testing:** Scale `fin-postgres-master` back to `1` (re-initializing its data directory as a standby first if split-brain writes occurred) and reset `fin-PostgresReplica` to `STANDBY_MODE = "on"`.

---

### 5. Manual `pg_dump` & `pg_restore` Commands

> **Important:**
>
> - Never pass -t (TTY) when redirecting binary/custom dump stdout (>), or terminal line-ending translation (\n -> \r\n) will corrupt the .dump archive.
> - Use pg_restore for custom-format .dump files (-Fc), and psql -f for plain-text .sql files.

#### Dump from Pod to Local Machine

```
# Custom compressed archive (.dump) — recommended
kubectl exec -i fin-postgres-master-0 -n finances -- \
  pg_dump -U postgres -Fc finances > finances.dump

# Global roles and permissions (.sql)
kubectl exec -i fin-postgres-master-0 -n finances -- \
  pg_dumpall -U postgres --globals-only > globals.sql
```

#### Copy Dump to Pod & Restore

```
# 1. Copy local archive into the pod's writable /tmp directory
kubectl cp finances.dump finances/fin-postgres-master-0:/tmp/finances.dump

# 2. Restore into an existing database (clean overwrite)
kubectl exec -it fin-postgres-master-0 -n finances -- \
  pg_restore -U postgres -d finances --clean --if-exists --no-owner --role=admin_user /tmp/finances.dump

# 3. Clean up the temporary file inside the pod
kubectl exec -it fin-postgres-master-0 -n finances -- rm -f /tmp/finances.dump
```
