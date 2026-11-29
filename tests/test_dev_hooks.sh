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
    [[ -f "$f" ]] && kill "$(cat "$f")" 2>/dev/null || true
  done
  rm -rf "${TEST_TMP:?}"
  _mock_cleanup
  return 0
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

# ────────────────────────────────────────
echo ""
echo "  Dev — failed deploy keeps the old version serving, rollback restores files"
# ────────────────────────────────────────

export MUSTER_DEV_START_WAIT=1
R="$TEST_TMP/gitdev"
mkdir -p "$R"
PORT_R=$(_free_port)
_gc() { git -C "$R" -c user.email=t@t -c user.name=t commit -qam "$1"; }
cat > "$R/app.py" <<PY
import http.server
PORT = ${PORT_R}
http.server.HTTPServer(("127.0.0.1", PORT), http.server.SimpleHTTPRequestHandler).serve_forever()
PY
echo 'requests' > "$R/requirements.txt"
echo v1 > "$R/version.txt"
git -C "$R" init -q
git -C "$R" add app.py requirements.txt version.txt
_gc v1
(cd "$R" && "$MUSTER_BIN" setup --scan </dev/null >/dev/null 2>&1)
# Retries: a just-(re)started app can take a few seconds to listen on slow CI runners
_get() {
  local out="" i=0
  while (( i < 30 )); do
    out=$(curl -s --max-time 3 "http://127.0.0.1:${PORT_R}/version.txt" 2>/dev/null || true)
    [[ -n "$out" ]] && break
    sleep 0.5
    i=$((i + 1))
  done
  printf '%s' "$out"
}
_mus() { RC=0; OUT=$(cd "$R" && "$MUSTER_BIN" "$@" </dev/null 2>&1) || RC=$?; }

_mus deploy gitdev
_test_eq "v1 deploys" "0" "$RC"
_test_eq "v1 serving" "v1" "$(_get)"
echo v2 > "$R/version.txt"; _gc v2
_B=$(git -C "$R" rev-parse HEAD)
_mus deploy gitdev
_test_eq "v2 deploys" "0" "$RC"
_test_eq "v2 serving" "v2" "$(_get)"
_test_eq "successful deploys recorded" "2" "$(wc -l < "$R/.muster/pids/gitdev.deployed" | tr -d ' ')"

echo 'this is not python(' > "$R/app.py"; echo v3 > "$R/version.txt"; _gc broken
_mus deploy gitdev
_test_eq "broken deploy fails" "1" "$RC"
_test_contains "deploy says the last good version is back" "serving ${_B:0:7} again" "$OUT"
_test_eq "old version keeps serving after the failed deploy" "v2" "$(_get)"
_test_contains "working tree untouched by the fallback" "not python" "$(cat "$R/app.py")"
_test_contains "broken deploy not recorded" "$_B" "$(tail -1 "$R/.muster/pids/gitdev.deployed")"

echo 'dirty' >> "$R/requirements.txt"
_mus rollback gitdev
_test_eq "rollback refuses with uncommitted changes" "1" "$RC"
_test_contains "rollback explains the dirty tree" "uncommitted changes" "$OUT"
git -C "$R" checkout -q -- requirements.txt

_mus rollback gitdev
_test_eq "rollback restores the previous deployed commit" "0" "$RC"
_test_eq "rolled-back files are the v2 ones" "v2" "$(cat "$R/version.txt")"
_test_eq "branch unchanged (rollback is uncommitted changes)" "broken" "$(git -C "$R" log -1 --format=%s)"
_test_eq "v2 serving from the project after rollback" "v2" "$(_get)"
_test "snapshot removed after rollback" test ! -d "$R/.muster/pids/gitdev.prev"
_mus status
_test_contains "healthy after rollback" "1 healthy" "$OUT"
(cd "$R" && bash .muster/hooks/gitdev/cleanup.sh >/dev/null 2>&1) || true

# ────────────────────────────────────────
echo ""
echo "  Dev — a stale PID file naming muster's own process tree is never stopped (issue #27)"
# ────────────────────────────────────────

# After a container restart PIDs start over, so a kept PID file can name the
# process running the hook (muster, its shell, the docker exec session).
K="$TEST_TMP/stale"
_gen "$K" dev "sleep 30" ""
mkdir -p "$K/.muster/pids"
for _h in deploy rollback cleanup; do
  cat > "$TEST_TMP/outer.sh" <<EOF
echo \$\$ > "$K/.muster/pids/web.pid"
MUSTER_START_CMD="sleep 30" MUSTER_DEV_START_WAIT=1 bash "$K/.muster/hooks/web/${_h}.sh" >/dev/null 2>&1 || true
echo "outer survived"
EOF
  OUT=$(cd "$K" && bash "$TEST_TMP/outer.sh" 2>&1) || true
  _test_contains "${_h}.sh never signals an ancestor named in the PID file" "outer survived" "$OUT"
  [[ -f "$K/.muster/pids/web.pid" ]] && kill "$(cat "$K/.muster/pids/web.pid")" 2>/dev/null || true
  rm -f "$K/.muster/pids/web.pid"
done
# ...and a real app PID is still stopped and replaced
_hook "$K" deploy "MUSTER_START_CMD=sleep 30" MUSTER_DEV_START_WAIT=1
_old=$(cat "$K/.muster/pids/web.pid" 2>/dev/null || true)
_hook "$K" deploy "MUSTER_START_CMD=sleep 30" MUSTER_DEV_START_WAIT=1
_test_contains "redeploy still stops the running app" "Stopping web (PID ${_old})" "$OUT"
sleep 0.3
_gone=yes; kill -0 "${_old:-999999}" 2>/dev/null && _gone=no
_test_eq "old app process is gone" "yes" "$_gone"
(cd "$K" && bash .muster/hooks/web/cleanup.sh >/dev/null 2>&1) || true

# ────────────────────────────────────────
echo ""
echo "  Deploy/rollback output — no stale progress line, one Rolling back"
# ────────────────────────────────────────

F="$TEST_TMP/failing"
mkdir -p "$F"
(cd "$F" && "$MUSTER_BIN" setup --stack dev --services web --cmd 'web=exit 3' </dev/null >/dev/null 2>&1)
_pty=$(python3 "$SCRIPT_DIR/pty_drive.py" "$F" 30 "kill=>What do you want" -- env -u CI -u GITHUB_ACTIONS -u GITLAB_CI -u MUSTER_NONINTERACTIVE "$MUSTER_BIN" deploy 2>&1) || true
_test_contains "failed deploy erases the live box + Deploying bar" $'\033[J' "$_pty"
_test_contains "failed deploy shows a failed progress bar in its place" "web failed" "$_pty"
_test_eq "the Deploying bar isn't redrawn after the failure" "1" \
  "$(printf '%s' "$_pty" | grep -c 'Deploying web\.\.\.' || true)"

R2="$TEST_TMP/rb"
_gen "$R2" dev "sleep 30" ""
(cd "$R2" && "$MUSTER_BIN" setup --stack dev --services web --cmd 'web=sleep 30' </dev/null >/dev/null 2>&1)
RC=0
OUT=$(cd "$R2" && "$MUSTER_BIN" rollback web </dev/null 2>&1) || RC=$?
_test_eq "rollback (piped) succeeds" "0" "$RC"
_test_eq "\"Rolling back web\" printed once" "1" "$(printf '%s\n' "$OUT" | grep -c 'Rolling back web')"

# ────────────────────────────────────────
echo ""
echo "  Status — hooks waiting for approval are not \"unhealthy\""
# ────────────────────────────────────────

S="$TEST_TMP/appr"
mkdir -p "$S"
(cd "$S" && "$MUSTER_BIN" setup --stack dev --services web --cmd 'web=sleep 30' </dev/null >/dev/null 2>&1)
jq '.services.web.deploy_timeout = 60' "$S/muster.json" > "$S/m.tmp" && mv "$S/m.tmp" "$S/muster.json"
RC=0
OUT=$(cd "$S" && "$MUSTER_BIN" status </dev/null 2>&1) || RC=$?
_test_contains "edited muster.json → needs approval (muster.json changed)" "needs approval (muster.json changed)" "$OUT"
_test_contains "summary counts it separately" "1 needs approval" "$OUT"
_test_not_contains "not counted as unhealthy" "unhealthy" "$OUT"
_test_contains "hint says to approve muster.json" "muster hooks approve   (muster.json changed" "$OUT"
_test_not_contains "no muster logs hint with an empty service" "muster logs  --tail" "$OUT"

(cd "$S" && "$MUSTER_BIN" hooks approve --yes </dev/null >/dev/null 2>&1)
echo '# local tweak' >> "$S/.muster/hooks/web/health.sh"
RC=0
OUT=$(cd "$S" && "$MUSTER_BIN" status </dev/null 2>&1) || RC=$?
_test_contains "edited health.sh → needs approval (hooks changed)" "needs approval (hooks changed)" "$OUT"
_test_contains "hint names the service to approve" "muster hooks approve web" "$OUT"

_test_summary
