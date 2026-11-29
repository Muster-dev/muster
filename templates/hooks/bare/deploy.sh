#!/usr/bin/env bash
set -euo pipefail
# Deploy {{SERVICE_NAME}} on this machine.
#
# How it runs:
#   - a systemd unit named {{SERVICE_NAME}}.service exists → sudo systemctl restart
#   - no unit (or no systemd, e.g. a container) → the start command runs in the
#     background, PID in .muster/pids/{{SERVICE_NAME}}.pid, output in
#     .muster/logs/{{SERVICE_NAME}}.log
#
# Start command: "start" in muster.json (MUSTER_START_CMD), set it with
#   muster setup --cmd {{SERVICE_NAME}}="python3 app.py"
# Code updates: muster pulls before this hook when "git_pull" is enabled for
# the service (muster setup --git-pull {{SERVICE_NAME}}); nothing to do here.

SERVICE="{{SERVICE_NAME}}"
PORT="{{PORT}}"
: "${SERVICE:?SERVICE is required}"
# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"
START_CMD="${MUSTER_START_CMD:-}"
[[ -z "$START_CMD" ]] && START_CMD='{{START_CMD}}'
PID_FILE=".muster/pids/${SERVICE}.pid"
LOG_FILE=".muster/logs/${SERVICE}.log"

_has_unit() {
  command -v systemctl >/dev/null 2>&1 && systemctl cat "${SERVICE}.service" >/dev/null 2>&1
}

echo "Building ${SERVICE}..."
# TODO: add your build step if there is one, for example:
# make build
# go build -o "${SERVICE}" .
# pip install -r requirements.txt

if _has_unit; then
  echo "Restarting ${SERVICE} (systemd)..."
  sudo systemctl restart "${SERVICE}"
  sleep 2
  if systemctl is-active --quiet "${SERVICE}"; then
    echo "${SERVICE} deployed"
  else
    echo "${SERVICE} failed to start — see: journalctl -u ${SERVICE} -n 50"
    exit 1
  fi
  exit 0
fi

if [[ -z "$START_CMD" ]]; then
  echo "No systemd unit '${SERVICE}.service' and no start command for ${SERVICE}." >&2
  echo "Fix it one of these ways:" >&2
  echo "  muster setup --cmd ${SERVICE}=\"python3 app.py\"   (runs it under a PID file)" >&2
  echo "  create /etc/systemd/system/${SERVICE}.service       (then sudo systemctl daemon-reload)" >&2
  echo "  edit .muster/hooks/${SERVICE}/deploy.sh" >&2
  exit 1
fi

mkdir -p .muster/pids .muster/logs
if [[ -f "$PID_FILE" ]]; then
  old_pid=$(cat "$PID_FILE" 2>/dev/null || true)
  if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
    echo "Stopping ${SERVICE} (PID ${old_pid})..."
    kill "$old_pid" 2>/dev/null || true
    sleep 1
    kill -0 "$old_pid" 2>/dev/null && kill -9 "$old_pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
fi

echo "Starting ${SERVICE}: ${START_CMD}"
nohup bash -c "${START_CMD}" > "$LOG_FILE" 2>&1 &
echo $! > "$PID_FILE"
sleep 2
if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "${SERVICE} started (PID $(cat "$PID_FILE"))"
  echo "Note: not supervised — it won't come back after a reboot. A systemd unit"
  echo "named ${SERVICE}.service is used automatically once it exists."
else
  echo "${SERVICE} failed to start — last 20 lines of ${LOG_FILE}:"
  tail -20 "$LOG_FILE"
  rm -f "$PID_FILE"
  exit 1
fi
