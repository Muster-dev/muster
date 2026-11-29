#!/usr/bin/env bash
set -euo pipefail
# Stream logs for {{SERVICE_NAME}}: journalctl for a systemd unit, else the
# log file written by deploy.sh

SERVICE="{{SERVICE_NAME}}"
# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

if command -v systemctl >/dev/null 2>&1 && systemctl cat "${SERVICE}.service" >/dev/null 2>&1; then
  exec journalctl -u "${SERVICE}" -f --no-pager -n 100
fi

LOG_FILE=".muster/logs/${SERVICE}.log"
if [[ ! -f "$LOG_FILE" ]]; then
  echo "No log file: ${LOG_FILE}"
  echo "Is ${SERVICE} running? Try: muster deploy ${SERVICE}"
  exit 1
fi
tail -n 100 -f "$LOG_FILE"
