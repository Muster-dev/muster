#!/usr/bin/env bash
set -euo pipefail
# Health check for {{SERVICE_NAME}}: the systemd unit is active, or (no unit)
# the process in .muster/pids/{{SERVICE_NAME}}.pid is alive and, when a port
# is set, something accepts connections on it

SERVICE="{{SERVICE_NAME}}"
PORT="{{PORT}}"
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
[[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null || exit 1

# Port check (when one is set), retried briefly while the app binds
if [[ -n "$PORT" && "$PORT" != "0" ]]; then
  for _ in 1 2 3 4 5; do
    if (exec 3<>"/dev/tcp/127.0.0.1/${PORT}") 2>/dev/null || \
       (exec 3<>"/dev/tcp/localhost/${PORT}") 2>/dev/null; then
      exit 0
    fi
    sleep 1
  done
  echo "${SERVICE} is running but nothing answers on port ${PORT}" >&2
  exit 1
fi
exit 0
