#!/usr/bin/env bash
set -euo pipefail
# Stream logs for {{SERVICE_NAME}} (infrastructure) on Kubernetes

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

NAMESPACE="${MUSTER_K8S_NAMESPACE:-{{NAMESPACE}}}"
DEPLOY_NAME="${MUSTER_K8S_DEPLOYMENT:-{{K8S_DEPLOY_NAME}}}"

kubectl logs -n "$NAMESPACE" \
  "deployment/${DEPLOY_NAME}" \
  --all-containers \
  -f \
  --tail=100
