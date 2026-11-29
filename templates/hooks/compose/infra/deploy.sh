#!/usr/bin/env bash
set -euo pipefail
# Deploy {{SERVICE_NAME}} (infrastructure) via Docker Compose

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

COMPOSE_FILE="${COMPOSE_FILE:-{{COMPOSE_FILE}}}"
: "${COMPOSE_FILE:?COMPOSE_FILE is required}"

echo "Pulling {{SERVICE_NAME}} image..."
docker compose -f "$COMPOSE_FILE" pull {{SERVICE_NAME}}

echo "Starting {{SERVICE_NAME}}..."
docker compose -f "$COMPOSE_FILE" up -d {{SERVICE_NAME}}

echo "Waiting for container..."
sleep 3

echo "{{SERVICE_NAME}} deployed"
