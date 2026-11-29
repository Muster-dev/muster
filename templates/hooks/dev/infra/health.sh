#!/usr/bin/env bash
set -euo pipefail
# Health check for {{SERVICE_NAME}} (infrastructure) via Docker Compose

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

COMPOSE_FILE="${COMPOSE_FILE:-{{COMPOSE_FILE}}}"

if ! docker compose -f "$COMPOSE_FILE" ps {{SERVICE_NAME}} 2>/dev/null | grep -qi "running\|Up"; then
  exit 1
fi

exit 0
