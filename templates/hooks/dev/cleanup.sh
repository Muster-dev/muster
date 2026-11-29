#!/usr/bin/env bash
set -euo pipefail
# Cleanup {{SERVICE_NAME}} — kill process, remove PID + log files

# Run from the project root (hooks live in .muster/hooks/<service>/)
_root="${0%/.muster/hooks/*}"; [[ "$_root" != "$0" && -d "$_root" ]] && cd "$_root"

SERVICE="{{SERVICE_NAME}}"
PID_FILE=".muster/pids/${SERVICE}.pid"
LOG_FILE=".muster/logs/${SERVICE}.log"

# PID from the PID file, only when it can be ours: a number > 1 that isn't
# this hook or one of its ancestors (muster, a shell, an ssh or docker exec
# session). After a container restart PIDs start over, so a kept PID file
# can name one of those — never stop them.
_ppid() {
  local p
  p=$(ps -o ppid= -p "$1" 2>/dev/null || true)
  [[ -z "${p// /}" && -r "/proc/$1/status" ]] && p=$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/$1/status" 2>/dev/null || true)
  printf '%s' "${p// /}"
}
_safe_pid() {
  local p a=$$ n=0
  p=$(cat "$PID_FILE" 2>/dev/null || true)
  [[ "$p" =~ ^[0-9]+$ ]] && (( p > 1 )) || return 0
  while [[ "$a" =~ ^[0-9]+$ ]] && (( a > 1 && n < 64 )); do
    [[ "$a" == "$p" ]] && return 0
    a=$(_ppid "$a"); n=$((n + 1))
  done
  printf '%s' "$p"
}

if [[ -f "$PID_FILE" ]]; then
  pid=$(_safe_pid)
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    echo "Stopping ${SERVICE} (PID ${pid})..."
    kill "$pid" 2>/dev/null || true
    sleep 1
    kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
  echo "Removed PID file"
fi

if [[ -f "$LOG_FILE" ]]; then
  rm -f "$LOG_FILE"
  echo "Removed log file"
fi

echo "${SERVICE} cleanup complete"
