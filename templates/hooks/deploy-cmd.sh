#!/usr/bin/env bash
set -euo pipefail
# Deploy {{SERVICE_NAME}} with the project's own deploy command
#
# The command is "deploy_cmd" in muster.json, exported as MUSTER_DEPLOY_CMD.
# Change it with:
#   muster setup --deploy-cmd {{SERVICE_NAME}}="./deploy.sh {{SERVICE_NAME}}"
# health.sh, rollback.sh, logs.sh and cleanup.sh still come from the
# {{STACK}} templates.

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

DEPLOY_CMD="${MUSTER_DEPLOY_CMD:-}"
if [[ -z "$DEPLOY_CMD" ]]; then
  echo "No deploy command for {{SERVICE_NAME}} (\"deploy_cmd\" in muster.json is empty)." >&2
  echo "Set one with: muster setup --deploy-cmd {{SERVICE_NAME}}=\"./deploy.sh {{SERVICE_NAME}}\"" >&2
  exit 1
fi

echo "Running: ${DEPLOY_CMD}"
exec bash -c "$DEPLOY_CMD"
