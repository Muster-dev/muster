#!/usr/bin/env bash
set -euo pipefail
# Health check for {{SERVICE_NAME}}: the systemd unit is active, or (no unit)
# the process in .muster/pids/{{SERVICE_NAME}}.pid is alive

SERVICE="{{SERVICE_NAME}}"
: "${SERVICE:?SERVICE is required}"
# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

if command -v systemctl >/dev/null 2>&1 && systemctl cat "${SERVICE}.service" >/dev/null 2>&1; then
  systemctl is-active --quiet "${SERVICE}"
  exit $?
fi

PID_FILE=".muster/pids/${SERVICE}.pid"
[[ -f "$PID_FILE" ]] || exit 1
pid=$(cat "$PID_FILE" 2>/dev/null || true)
[[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
