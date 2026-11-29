#!/usr/bin/env bash
set -euo pipefail
# Cleanup {{SERVICE_NAME}} via Docker

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

echo "Removing stopped containers..."
docker rm "{{SERVICE_NAME}}" 2>/dev/null || true

echo "Pruning dangling images..."
docker image prune -f >/dev/null 2>&1 || true

echo "{{SERVICE_NAME}} cleanup complete"
