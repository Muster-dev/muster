#!/usr/bin/env bash
set -euo pipefail
# Deploy {{SERVICE_NAME}} — start dev process in background

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"
PORT="{{PORT}}"
# Start command: "start" in muster.json, exported as MUSTER_START_CMD, so
# deploy.sh and rollback.sh always run the same thing. The value below is
# only a fallback for older configs and for running this hook by hand.
START_CMD="${MUSTER_START_CMD:-}"
[[ -z "$START_CMD" ]] && START_CMD='{{START_CMD}}'
PID_DIR=".muster/pids"
LOG_DIR=".muster/logs"
: "${SERVICE:?SERVICE is required}"

mkdir -p "$PID_DIR" "$LOG_DIR"

PID_FILE="${PID_DIR}/${SERVICE}.pid"

if [[ -z "$START_CMD" ]]; then
  echo "No start command for ${SERVICE}." >&2
  echo "Set one with: muster setup --cmd ${SERVICE}=\"python3 app.py\"" >&2
  echo "(or add \"start\": \"...\" to services.${SERVICE} in muster.json)" >&2
  exit 1
fi
LOG_FILE="${LOG_DIR}/${SERVICE}.log"

# Kill existing process if running
if [[ -f "$PID_FILE" ]]; then
  old_pid=$(cat "$PID_FILE" 2>/dev/null)
  if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
    echo "Stopping existing ${SERVICE} (PID ${old_pid})..."
    kill "$old_pid" 2>/dev/null || true
    sleep 1
    kill -0 "$old_pid" 2>/dev/null && kill -9 "$old_pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
fi

echo "Starting ${SERVICE}: ${START_CMD}"
bash -c "${START_CMD}" > "$LOG_FILE" 2>&1 &
echo $! > "$PID_FILE"

sleep 2

if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "${SERVICE} started (PID $(cat "$PID_FILE"), port ${PORT})"
else
  echo "${SERVICE} failed to start — last 20 lines:"
  tail -20 "$LOG_FILE"
  exit 1
fi
