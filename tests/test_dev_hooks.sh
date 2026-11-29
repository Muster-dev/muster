#!/usr/bin/env bash
# tests/test_dev_hooks.sh — runtime behaviour of the generated dev and bare
# hooks: start command, PID files, no systemd fallback, git pull handling.
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MUSTER_BIN="$MUSTER_ROOT/bin/muster"

source "$SCRIPT_DIR/test_helpers.sh"
source "$SCRIPT_DIR/mock_helpers.sh"

TEST_TMP=$(mktemp -d)
export HOME="$TEST_TMP/home"
mkdir -p "$HOME/.muster"
printf '{"machine_role":"local"}\n' > "$HOME/.muster/settings.json"
export MUSTER_NO_VERIFY=true
_mock_init
# No systemd here (or no unit named after the service)
_mock_cmd systemctl 'exit 1'

# Stop every process a hook started, whatever happens
_dh_cleanup() {
  local f
  for f in "$TEST_TMP"/*/.muster/pids/*.pid; do
    [[ -f "$f" ]] && kill "$(cat "$f")" 2>/dev/null
  done
  rm -rf "${TEST_TMP:?}"
  _mock_cleanup
}
trap _dh_cleanup EXIT

source "$MUSTER_ROOT/lib/core/templates.sh"

# Generate one service's hooks into project dir $1 (stack $2, start cmd $3, port $4)
_gen() {
  local d="$1" stack="$2" cmd="$3" port="${4:-}"
  mkdir -p "$d/.muster/hooks/web"
  _setup_copy_hooks "$stack" "web" "web" "$d/.muster/hooks/web" \
    "docker-compose.yml" "Dockerfile" "k8s/web/" "default" "$port" "web" "$cmd"
}

# Run a hook by path from another directory (muster runs hooks from the cwd)
_hook() {
  local d="$1" h="$2"; shift 2
  RC=0
  OUT=$(cd "$TEST_TMP" && env "$@" "$d/.muster/hooks/web/${h}.sh" 2>&1) || RC=$?
}

# ────────────────────────────────────────
echo "  Bare — no systemd unit: start command under a PID file"
# ────────────────────────────────────────

B="$TEST_TMP/bare"
_gen "$B" bare ""
_test_not_contains "bare deploy.sh has no unconditional git pull" "git pull origin main" "$(cat "$B/.muster/hooks/web/deploy.sh")"

_hook "$B" deploy MUSTER_START_CMD=
_test_eq "bare deploy without unit or start command fails" "1" "$RC"
_test_contains "bare deploy names the fix" "muster setup --cmd web=" "$OUT"
_test_contains "bare deploy names the hook file" ".muster/hooks/web/deploy.sh" "$OUT"

_hook "$B" deploy "MUSTER_START_CMD=sleep 30"
_test_eq "bare deploy runs the start command" "0" "$RC"
_test_file_exists "bare deploy writes a PID file in the project" "$B/.muster/pids/web.pid"
_hook "$B" health
_test_eq "bare health: PID alive → healthy" "0" "$RC"
kill "$(cat "$B/.muster/pids/web.pid")" 2>/dev/null || true
sleep 0.2
_hook "$B" health
_test_eq "bare health: process gone → unhealthy" "1" "$RC"

_hook "$B" deploy "MUSTER_START_CMD=exit 3"
_test_eq "bare deploy fails when the process dies" "1" "$RC"

# ────────────────────────────────────────
echo ""
echo "  Setup — bare git pull only with an upstream"
# ────────────────────────────────────────

G="$TEST_TMP/gitbare"
mkdir -p "$G"
(cd "$G" && git init -q && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init)
RC=0
OUT=$(cd "$G" && "$MUSTER_BIN" setup --stack bare --services web </dev/null 2>&1) || RC=$?
_test_eq "bare setup in a repo without remote" "0" "$RC"
_test_eq "no remote → git_pull off" "false" "$(jq '.services.web | has("git_pull")' "$G/muster.json")"

U="$TEST_TMP/upstream"
git init -q --bare "$TEST_TMP/origin.git"
git clone -q "$TEST_TMP/origin.git" "$U" 2>/dev/null
(cd "$U" && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init && git push -q origin HEAD 2>/dev/null)
_br=$(git -C "$U" rev-parse --abbrev-ref HEAD)
RC=0
OUT=$(cd "$U" && "$MUSTER_BIN" setup --stack bare --services web </dev/null 2>&1) || RC=$?
_test_eq "bare setup in a repo with an upstream" "0" "$RC"
_test_eq "upstream → git_pull enabled from it" "true origin ${_br}" \
  "$(jq -r '.services.web.git_pull | "\(.enabled) \(.remote) \(.branch)"' "$U/muster.json")"

# ────────────────────────────────────────
echo ""
echo "  Dev — default health on a known port, hooks work from any directory"
# ────────────────────────────────────────

_free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }

D="$TEST_TMP/devapp"
mkdir -p "$D"
PORT_D=$(_free_port)
echo 'requests' > "$D/requirements.txt"
cat > "$D/app.py" <<PY
import http.server, os
PORT = int(os.environ.get("PORT", ${PORT_D}))
http.server.HTTPServer(("127.0.0.1", PORT), http.server.SimpleHTTPRequestHandler).serve_forever()
PY
RC=0
OUT=$(cd "$D" && "$MUSTER_BIN" setup --scan </dev/null 2>&1) || RC=$?
_test_eq "dev setup --scan on a plain app" "0" "$RC"
_test_eq "known port → tcp health enabled" "tcp ${PORT_D} true" \
  "$(jq -r '.services.devapp.health | "\(.type) \(.port) \(.enabled)"' "$D/muster.json")"
_test_contains "dev hooks get the detected port" "PORT=\"${PORT_D}\"" "$(cat "$D/.muster/hooks/devapp/health.sh")"

mkdir -p "$D/sub/dir"
RC=0
OUT=$(cd "$D/sub/dir" && "$MUSTER_BIN" deploy devapp </dev/null 2>&1) || RC=$?
_test_eq "deploy from a subdirectory" "0" "$RC"
_test_file_exists "PID file lands in the project, not the cwd" "$D/.muster/pids/devapp.pid"
_test "no stray .muster in the cwd" test ! -d "$D/sub/dir/.muster"
RC=0
OUT=$(cd "$D/sub/dir" && "$MUSTER_BIN" status </dev/null 2>&1) || RC=$?
_test_contains "status from a subdirectory sees it healthy" "1 healthy" "$OUT"
(cd "$D" && bash .muster/hooks/devapp/cleanup.sh >/dev/null 2>&1) || true

# Port set but nothing listening → unhealthy (the process alone isn't enough)
W="$TEST_TMP/portless"
_gen "$W" dev "sleep 30" "$(_free_port)"
_hook "$W" deploy
_test_eq "dev deploy of a process that never binds" "0" "$RC"
_hook "$W" health
_test_eq "dev health: port closed → unhealthy" "1" "$RC"
_test_contains "dev health says why" "nothing answers on port" "$OUT"

# No port → health only checks the process
N="$TEST_TMP/noport"
_gen "$N" dev "sleep 30" ""
_hook "$N" deploy
_hook "$N" health
_test_eq "dev health without a port: process alive → healthy" "0" "$RC"

_test_summary
