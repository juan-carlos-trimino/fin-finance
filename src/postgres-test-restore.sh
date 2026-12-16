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
