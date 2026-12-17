#!/usr/bin/env bash
set -euo pipefail

# The demo replaces previous sample resources. Require an explicit lab context.
: "${TASKFLOW_DEMO_CONTEXT:?Set TASKFLOW_DEMO_CONTEXT to your disposable lab context}"
if [[ "$(kubectl config current-context)" != "$TASKFLOW_DEMO_CONTEXT" ]]; then
  echo "Refusing to modify a different context." >&2
  exit 1
fi

PLATFORM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

kubectl -n velero delete restore cluster-config-demo-restore --ignore-not-found
if kubectl -n velero get backup cluster-config-demo >/dev/null 2>&1; then
  velero backup delete cluster-config-demo --confirm
  kubectl -n velero wait --for=delete backup/cluster-config-demo --timeout=2m
fi

kubectl apply -f "${PLATFORM_DIR}/velero/examples/config-demo-resources.yaml"
kubectl -n velero-config-demo wait \
  --for=condition=Ready pod/velero-demo-pod \
  --timeout=5m
kubectl apply -f "${PLATFORM_DIR}/velero/examples/config-backup.yaml"
kubectl -n velero wait \
  --for=jsonpath='{.status.phase}'=Completed \
  backup/cluster-config-demo \
  --timeout=10m

echo "Backup cluster-config-demo completed."
