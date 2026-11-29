#!/usr/bin/env bash
set -euo pipefail
# Stream logs for {{SERVICE_NAME}} (infrastructure) via Docker Compose

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

COMPOSE_FILE="${COMPOSE_FILE:-{{COMPOSE_FILE}}}"

docker compose -f "$COMPOSE_FILE" logs -f {{SERVICE_NAME}}
