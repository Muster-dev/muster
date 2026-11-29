#!/usr/bin/env bash
set -euo pipefail
# Deploy {{SERVICE_NAME}} — (re)start the dev process in the background.
#
# If the new process dies within MUSTER_DEV_START_WAIT seconds (default 2) and
# the old one was running, the last successfully deployed commit is restarted
# from a snapshot (.muster/pids/{{SERVICE_NAME}}.prev, made with git archive;
# your files are not touched) so the app keeps serving, and the deploy fails.
# Successful deploys from a clean git tree are recorded in
# .muster/pids/{{SERVICE_NAME}}.deployed (rollback.sh restores from it).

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
WAIT="${MUSTER_DEV_START_WAIT:-2}"
: "${SERVICE:?SERVICE is required}"

PID_FILE="${PID_DIR}/${SERVICE}.pid"
LOG_FILE="${LOG_DIR}/${SERVICE}.log"
GOOD_FILE="${PID_DIR}/${SERVICE}.deployed"
PREV_DIR="${PID_DIR}/${SERVICE}.prev"

if [[ -z "$START_CMD" ]]; then
  echo "No start command for ${SERVICE}." >&2
  echo "Set one with: muster setup --cmd ${SERVICE}=\"python3 app.py\"" >&2
  echo "(or add \"start\": \"...\" to services.${SERVICE} in muster.json)" >&2
  exit 1
fi
mkdir -p "$PID_DIR" "$LOG_DIR"

# Parent PID of $1 (ps, or /proc in minimal containers without ps)
_ppid() {
  local p
  p=$(ps -o ppid= -p "$1" 2>/dev/null || true)
  [[ -z "${p// /}" && -r "/proc/$1/status" ]] && p=$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/$1/status" 2>/dev/null || true)
  printf '%s' "${p// /}"
}
# Is $1 this hook or one of its ancestors (muster, a shell, an ssh or
# docker exec session)? After a container restart PIDs start over, so a
# kept PID file can name one of them — never stop those.
_ancestor() {
  local p=$$ n=0
  while [[ "$p" =~ ^[0-9]+$ ]] && (( p > 1 && n < 64 )); do
    [[ "$p" == "$1" ]] && return 0
    p=$(_ppid "$p"); n=$((n + 1))
  done
  return 1
}
# PID from the PID file, only when it can be ours (a number > 1 that isn't
# an ancestor of this hook)
_pid() {
  local p
  p=$(cat "$PID_FILE" 2>/dev/null || true)
  if [[ "$p" =~ ^[0-9]+$ ]] && (( p > 1 )) && ! _ancestor "$p"; then printf '%s' "$p"; fi
  return 0
}
_alive() { local p; p=$(_pid); [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null; }
_stop() {
  local p; p=$(_pid)
  if [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null; then
    echo "Stopping ${SERVICE} (PID ${p})..."
    kill "$p" 2>/dev/null || true
    sleep 1
    kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
}
# Start the command in directory $1, wait, report whether it stayed up
_start() {
  (cd "$1" && exec bash -c "$START_CMD") >> "$LOG_FILE" 2>&1 &
  echo $! > "$PID_FILE"
  sleep "$WAIT"
  _alive
}
_git() { git rev-parse --is-inside-work-tree >/dev/null 2>&1; }
# No uncommitted changes in tracked files (muster's own files don't count)
_clean() { git diff --quiet HEAD -- . ':(exclude)muster.json' ':(exclude).muster' ':(exclude).gitignore' 2>/dev/null; }

was_running=false
_alive && was_running=true
_stop

echo "Starting ${SERVICE}: ${START_CMD}"
: > "$LOG_FILE"
if _start .; then
  echo "${SERVICE} started (PID $(_pid)${PORT:+, port ${PORT}})"
  rm -rf "$PREV_DIR"
  if _git && _clean; then
    head=$(git rev-parse HEAD)
    [[ "$(tail -1 "$GOOD_FILE" 2>/dev/null || true)" == "$head" ]] || echo "$head" >> "$GOOD_FILE"
  fi
  exit 0
fi

echo "${SERVICE} failed to start — last 20 lines:"
tail -20 "$LOG_FILE"
rm -f "$PID_FILE"
[[ "$was_running" == "true" ]] || exit 1

# The old version was running: bring the last good one back
good=""
if _git && [[ -f "$GOOD_FILE" ]]; then
  good=$(tail -1 "$GOOD_FILE")
  git cat-file -e "${good}^{commit}" 2>/dev/null || good=""
fi
if [[ -n "$good" ]] && { [[ "$(git rev-parse HEAD)" != "$good" ]] || ! _clean; }; then
  echo ""
  echo "Restarting the last good version (${good:0:7}) so ${SERVICE} keeps serving..."
  rm -rf "$PREV_DIR"
  mkdir -p "$PREV_DIR"
  # (the project may be a subdirectory of the repo: archive just that tree)
  git archive "${good}:$(git rev-parse --show-prefix)" | tar -x -C "$PREV_DIR"
  # Untracked dependencies and config the app needs at runtime
  for d in node_modules .venv venv vendor .env; do
    [[ -e "$d" && ! -e "${PREV_DIR}/${d}" ]] && ln -s "$PWD/$d" "${PREV_DIR}/${d}"
  done
  if _start "$PREV_DIR"; then
    echo "${SERVICE} is serving ${good:0:7} again (PID $(_pid)). Your files are unchanged."
    echo "Fix and deploy again, or restore that version's files: muster rollback ${SERVICE}"
  else
    rm -f "$PID_FILE"
    echo "The previous version failed to start too — ${SERVICE} is down."
  fi
else
  echo ""
  echo "Restarting the previous command so ${SERVICE} isn't left down..."
  if _start .; then
    echo "${SERVICE} restarted (PID $(_pid)), but this deploy failed."
  else
    rm -f "$PID_FILE"
    echo "It failed again — ${SERVICE} is down. No earlier deployed commit is"
    echo "recorded (deploys from a git repo with everything committed are)."
  fi
fi
exit 1
