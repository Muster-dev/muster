#!/usr/bin/env bash
set -euo pipefail
# Deploy {{SERVICE_NAME}} via Docker

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"
TAG="${IMAGE_TAG:-latest}"
: "${SERVICE:?SERVICE is required}"

echo "Building ${SERVICE}..."
docker build -t "${SERVICE}:${TAG}" -f "{{DOCKERFILE}}" .

echo "Stopping existing container..."
docker stop "${SERVICE}" 2>/dev/null || true
docker rm "${SERVICE}" 2>/dev/null || true

echo "Starting ${SERVICE}..."
docker run -d \
  --name "${SERVICE}" \
  --restart unless-stopped \
  -p {{PORT}}:{{PORT}} \
  "${SERVICE}:${TAG}"

sleep 2
echo "${SERVICE} deployed"
