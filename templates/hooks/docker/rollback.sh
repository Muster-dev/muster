#!/usr/bin/env bash
set -euo pipefail
# Rollback {{SERVICE_NAME}} via Docker

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"

echo "Stopping ${SERVICE}..."
docker stop "${SERVICE}" 2>/dev/null || true
docker rm "${SERVICE}" 2>/dev/null || true

# Restart with previous image
echo "Starting previous version..."
docker run -d \
  --name "${SERVICE}" \
  --restart unless-stopped \
  -p {{PORT}}:{{PORT}} \
  "${SERVICE}:previous" # TODO: adjust your rollback image tag

echo "${SERVICE} rolled back"
