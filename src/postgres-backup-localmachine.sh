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
