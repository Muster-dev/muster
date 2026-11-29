#!/usr/bin/env bash
set -euo pipefail
# Rollback {{SERVICE_NAME}} (infrastructure) via Docker

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"
IMAGE="{{SERVICE_IMAGE}}"

echo "Stopping ${SERVICE}..."
docker stop "${SERVICE}" 2>/dev/null || true
docker rm "${SERVICE}" 2>/dev/null || true

# Restart with same image
echo "Restarting ${SERVICE}..."
docker run -d \
  --name "${SERVICE}" \
  --restart unless-stopped \
  -p {{PORT}}:{{PORT}} \
  "${IMAGE}"

echo "${SERVICE} rolled back"
