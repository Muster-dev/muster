#!/usr/bin/env bash
set -euo pipefail
# Health check for {{SERVICE_NAME}}: the process in .muster/pids/ is alive and,
# when a port is set, something accepts connections on it

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"
PORT="{{PORT}}"
PID_FILE=".muster/pids/${SERVICE}.pid"
: "${SERVICE:?SERVICE is required}"

# Check PID is alive
if [[ ! -f "$PID_FILE" ]]; then
  echo "${SERVICE} isn't running (no ${PID_FILE})" >&2
  exit 1
fi

pid=$(cat "$PID_FILE" 2>/dev/null || true)
if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
  echo "${SERVICE} isn't running (PID ${pid:-?} is gone)" >&2
  exit 1
fi

# Port check: retried briefly so an app that is still binding can catch up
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
