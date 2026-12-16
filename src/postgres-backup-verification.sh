#!/bin/bash
set -euo pipefail

# ./verify-backup.sh
# Or target a specific backup folder:
# ./verify-backup.sh 20261214_221707

NAMESPACE="finances"
PVC_NAME="postgres-backup-pvc"
IMAGE="docker.io/library/postgres:18.7-trixie"
TARGET_DIR="${1:-}" # Optional: pass e.g. 20261214_221707, or leave blank for latest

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
