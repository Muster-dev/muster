#!/usr/bin/env bash
set -euo pipefail
# Stream logs for {{SERVICE_NAME}}

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"
LOG_FILE=".muster/logs/${SERVICE}.log"

if [[ ! -f "$LOG_FILE" ]]; then
  echo "No log file: ${LOG_FILE}"
  echo "Is ${SERVICE} running? Try: muster deploy"
  exit 1
fi

tail -f "$LOG_FILE"
