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
kubectl -n velero-config-demo delete pod velero-demo-pod \
  --ignore-not-found --wait=true
kubectl apply -f "${PLATFORM_DIR}/velero/examples/config-restore.yaml"
kubectl -n velero wait \
  --for=jsonpath='{.status.phase}'=Completed \
  restore/cluster-config-demo-restore \
  --timeout=10m

kubectl -n velero-config-demo wait \
  --for=condition=Ready pod/velero-demo-pod \
  --timeout=5m
kubectl -n velero-config-demo get pod velero-demo-pod -o wide
