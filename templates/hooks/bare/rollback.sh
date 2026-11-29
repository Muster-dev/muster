#!/usr/bin/env bash
set -euo pipefail
# Rollback {{SERVICE_NAME}}: go back one commit (git repos only), then restart
# the same way deploy.sh does (systemd unit, or the start command under a PID
# file).

SERVICE="{{SERVICE_NAME}}"
# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"
START_CMD="${MUSTER_START_CMD:-}"
[[ -z "$START_CMD" ]] && START_CMD='{{START_CMD}}'
PID_FILE=".muster/pids/${SERVICE}.pid"
LOG_FILE=".muster/logs/${SERVICE}.log"

echo "Rolling back ${SERVICE}..."
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git checkout HEAD~1 # TODO: adjust rollback strategy
fi

echo "Rebuilding..."
# TODO: adjust build command
# make build

if command -v systemctl >/dev/null 2>&1 && systemctl cat "${SERVICE}.service" >/dev/null 2>&1; then
  echo "Restarting ${SERVICE} (systemd)..."
  sudo systemctl restart "${SERVICE}"
  sleep 2
  if systemctl is-active --quiet "${SERVICE}"; then
    echo "${SERVICE} rolled back"
  else
    echo "${SERVICE} rollback failed"
    exit 1
  fi
  exit 0
fi

if [[ -z "$START_CMD" ]]; then
  echo "No systemd unit '${SERVICE}.service' and no start command — set one with:" >&2
  echo "  muster setup --cmd ${SERVICE}=\"python3 app.py\"" >&2
  exit 1
fi
mkdir -p .muster/pids .muster/logs
if [[ -f "$PID_FILE" ]]; then
  old_pid=$(cat "$PID_FILE" 2>/dev/null || true)
  if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
    kill "$old_pid" 2>/dev/null || true
    sleep 1
    kill -0 "$old_pid" 2>/dev/null && kill -9 "$old_pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
fi
nohup bash -c "${START_CMD}" > "$LOG_FILE" 2>&1 &
echo $! > "$PID_FILE"
sleep 2
if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "${SERVICE} rolled back (PID $(cat "$PID_FILE"))"
else
  echo "${SERVICE} rollback failed — last 20 lines of ${LOG_FILE}:"
  tail -20 "$LOG_FILE"
  rm -f "$PID_FILE"
  exit 1
fi
