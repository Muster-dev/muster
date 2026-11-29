#!/usr/bin/env bash
set -euo pipefail
# Cleanup {{SERVICE_NAME}} (infrastructure) via Docker Compose

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

COMPOSE_FILE="${COMPOSE_FILE:-{{COMPOSE_FILE}}}"

echo "Stopping {{SERVICE_NAME}}..."
docker compose -f "$COMPOSE_FILE" stop {{SERVICE_NAME}} 2>/dev/null || true

echo "Removing container..."
docker compose -f "$COMPOSE_FILE" rm -f {{SERVICE_NAME}} 2>/dev/null || true

echo "{{SERVICE_NAME}} cleanup complete"
