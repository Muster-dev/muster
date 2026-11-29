#!/usr/bin/env bash
set -euo pipefail
# Rollback {{SERVICE_NAME}} (infrastructure) — restart via Docker Compose

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

COMPOSE_FILE="${COMPOSE_FILE:-{{COMPOSE_FILE}}}"

echo "Restarting {{SERVICE_NAME}}..."
docker compose -f "$COMPOSE_FILE" stop {{SERVICE_NAME}}
docker compose -f "$COMPOSE_FILE" up -d {{SERVICE_NAME}}

echo "{{SERVICE_NAME}} restarted"
