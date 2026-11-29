#!/usr/bin/env bash
set -euo pipefail
# Rollback {{SERVICE_NAME}} — restore the previous deployed version, restart.
#
# In a git repo, the files of the newest successfully deployed commit that
# isn't HEAD (.muster/pids/{{SERVICE_NAME}}.deployed, written by deploy.sh)
# are restored with git restore/checkout: your branch is unchanged and the
# rollback shows up as uncommitted changes (commit it, or undo it with
# `git checkout HEAD -- .`). muster.json, .muster/ and .gitignore are left
# alone. Refuses when tracked files have uncommitted changes. Without git or
# without a recorded commit, it restarts the current code.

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

PID_FILE="${PID_DIR}/${SERVICE}.pid"
LOG_FILE="${LOG_DIR}/${SERVICE}.log"
GOOD_FILE="${PID_DIR}/${SERVICE}.deployed"
PREV_DIR="${PID_DIR}/${SERVICE}.prev"
EXCLUDE=(':(exclude)muster.json' ':(exclude).muster' ':(exclude).gitignore')

if [[ -z "$START_CMD" ]]; then
  echo "No start command for ${SERVICE}." >&2
  echo "Set one with: muster setup --cmd ${SERVICE}=\"python3 app.py\"" >&2
  echo "(or add \"start\": \"...\" to services.${SERVICE} in muster.json)" >&2
  exit 1
fi
mkdir -p "$PID_DIR" "$LOG_DIR"

target=""
if git rev-parse --is-inside-work-tree >/dev/null 2>&1 && [[ -f "$GOOD_FILE" ]]; then
  head=$(git rev-parse HEAD)
  while IFS= read -r c; do
    [[ -n "$c" && "$c" != "$head" ]] || continue
    git cat-file -e "${c}^{commit}" 2>/dev/null && target="$c"
  done < "$GOOD_FILE"
  if [[ -n "$target" ]]; then
    if ! git diff --quiet HEAD -- . "${EXCLUDE[@]}" 2>/dev/null; then
      echo "Can't roll back ${SERVICE}: tracked files have uncommitted changes." >&2
      echo "Commit or stash them first (git stash), then run: muster rollback ${SERVICE}" >&2
      exit 1
    fi
    echo "Restoring the files of ${target:0:7} (last good deploy before HEAD)..."
    if ! git restore --source="$target" --staged --worktree -- . "${EXCLUDE[@]}" 2>/dev/null; then
      git checkout "$target" -- . "${EXCLUDE[@]}"
    fi
    # Forget deploys newer than the target so a second rollback goes further back
    awk -v t="$target" '{ l[NR] = $0; if ($0 == t) n = NR } END { for (i = 1; i <= n; i++) print l[i] }' \
      "$GOOD_FILE" > "${GOOD_FILE}.tmp" && mv "${GOOD_FILE}.tmp" "$GOOD_FILE"
  else
    echo "No earlier deployed commit recorded — restarting the current code."
  fi
fi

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

# Stop whatever runs now (also a snapshot started by a failed deploy)
old_pid=$(_safe_pid)
if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
  echo "Stopping ${SERVICE} (PID ${old_pid})..."
  kill "$old_pid" 2>/dev/null || true
  sleep 1
  kill -0 "$old_pid" 2>/dev/null && kill -9 "$old_pid" 2>/dev/null || true
fi
rm -f "$PID_FILE"
rm -rf "$PREV_DIR"

echo "Restarting ${SERVICE}: ${START_CMD}"
: > "$LOG_FILE"
bash -c "${START_CMD}" >> "$LOG_FILE" 2>&1 &
echo $! > "$PID_FILE"
sleep "$WAIT"

if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "${SERVICE} restarted (PID $(cat "$PID_FILE")${PORT:+, port ${PORT}})"
  if [[ -n "$target" ]]; then
    echo "Files restored from ${target:0:7}; git status shows the rollback as uncommitted changes."
  fi
else
  echo "${SERVICE} restart failed — last 20 lines:"
  tail -20 "$LOG_FILE"
  rm -f "$PID_FILE"
  exit 1
fi
