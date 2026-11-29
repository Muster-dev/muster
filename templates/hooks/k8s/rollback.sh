#!/usr/bin/env bash
set -euo pipefail
# Rollback {{SERVICE_NAME}} on Kubernetes

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

NAMESPACE="${MUSTER_K8S_NAMESPACE:-{{NAMESPACE}}}"
SERVICE="${MUSTER_K8S_SERVICE:-{{SERVICE_NAME}}}"
DEPLOY_NAME="${MUSTER_K8S_DEPLOYMENT:-{{K8S_DEPLOY_NAME}}}"

echo "Rolling back ${SERVICE}..."
kubectl rollout undo "deployment/${DEPLOY_NAME}" -n "$NAMESPACE"

echo "Waiting for rollback..."
kubectl rollout status "deployment/${DEPLOY_NAME}" -n "$NAMESPACE" --timeout="${MUSTER_DEPLOY_TIMEOUT:-120}s"

echo "${SERVICE} rolled back"
