#!/usr/bin/env bash
set -euo pipefail
# Cleanup {{SERVICE_NAME}}: old journal logs (systemd), or a stale PID file

SERVICE="{{SERVICE_NAME}}"
# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

if command -v systemctl >/dev/null 2>&1 && systemctl cat "${SERVICE}.service" >/dev/null 2>&1; then
  echo "Cleaning old journal logs..."
  sudo journalctl --vacuum-time=7d -u "${SERVICE}" 2>/dev/null || true
fi

PID_FILE=".muster/pids/${SERVICE}.pid"
if [[ -f "$PID_FILE" ]]; then
  pid=$(cat "$PID_FILE" 2>/dev/null || true)
  if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$PID_FILE"
    echo "Removed stale PID file"
  fi
fi

echo "${SERVICE} cleanup complete"
