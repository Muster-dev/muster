#!/usr/bin/env bash
set -euo pipefail
# Stream logs for {{SERVICE_NAME}} (infrastructure) via Docker

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

docker logs -f "{{SERVICE_NAME}}" --tail=100
