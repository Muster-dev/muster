#!/usr/bin/env bash
# tests/test_setup_smart.sh — setup re-run (update/merge, edited hooks kept),
# atomic writes on interrupt, key sanitizing, empty projects, did-you-mean.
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
unset NO_COLOR
_mock_init
# compose v2 available, daemon up
_mock_cmd docker 'exit 0'
trap 'rm -rf "${TEST_TMP:?}"; _mock_cleanup' EXIT

_mk_compose() {
  local d="$1"
  mkdir -p "$d"
  cat > "$d/docker-compose.yml" <<'YAML'
services:
  api:
    build: .
    ports:
      - "3000:3000"
  redis:
    image: redis:7
YAML
  echo 'FROM node:20' > "$d/Dockerfile"
}

_run() {
  local d="$1"; shift
  RC=0
  OUT=$(cd "$d" && "$MUSTER_BIN" "$@" </dev/null 2>&1) || RC=$?
}

# ────────────────────────────────────────
echo "  Setup re-run — update keeps edits"
# ────────────────────────────────────────

P="$TEST_TMP/shop"
_mk_compose "$P"
_run "$P" setup --scan
_test_eq "first setup succeeds" "0" "$RC"
_test_file_exists "muster.json written" "$P/muster.json"
_test_file_exists "generated-hook checksums recorded" "$P/.muster/.template_hashes"

# The user customizes things
echo 'echo "my custom step"' >> "$P/.muster/hooks/api/deploy.sh"
jq '.services.api.deploy_timeout = 300' "$P/muster.json" > "$P/m.tmp" && mv "$P/m.tmp" "$P/muster.json"
# A health check the scan can't infer (issue #24: summary showed "disabled")
jq '.services.api.health = {"type":"http","endpoint":"/hz","port":3999,"timeout":10,"enabled":true}' "$P/muster.json" > "$P/m.tmp" && mv "$P/m.tmp" "$P/muster.json"
_redis_before=$(cksum < "$P/.muster/hooks/redis/deploy.sh")

# ...and adds a service
cat >> "$P/docker-compose.yml" <<'YAML'
  worker:
    build: .
YAML

_run "$P" setup --scan
_test_eq "re-run without --update/--force refuses" "1" "$RC"
_test_contains "refusal explains --update and --force" "--update" "$OUT"

_run "$P" setup --scan --update
_test_eq "setup --update succeeds" "0" "$RC"
_test_contains "edited hook kept" "my custom step" "$(cat "$P/.muster/hooks/api/deploy.sh")"
_test_contains "tells the user which hooks were kept" "Kept your edited hooks: api/deploy.sh" "$OUT"
_test_file_exists "new service gets hooks" "$P/.muster/hooks/worker/deploy.sh"
_test_eq "new service added to muster.json" "true" "$(jq '.services | has("worker")' "$P/muster.json")"
_test_eq "custom muster.json value preserved" "300" "$(jq -r '.services.api.deploy_timeout' "$P/muster.json")"
_test_eq "custom health check preserved" "3999" "$(jq -r '.services.api.health.port' "$P/muster.json")"
_test_contains "summary shows the merged health, not the scan" "http :3999/hz" "$OUT"
_test_contains "new service in deploy_order" "worker" "$(jq -r '.deploy_order | join(",")' "$P/muster.json")"
_test_contains "reports the new service" "Added new service: worker" "$OUT"
_test_eq "unedited hooks are refreshed in place" "$_redis_before" "$(cksum < "$P/.muster/hooks/redis/deploy.sh")"
_test "no staging dirs left behind" bash -c "! ls -d '$P'/.muster-setup.* >/dev/null 2>&1"

# Start over: regenerates, but backs the edited hook up first
_run "$P" setup --scan --force
_test_eq "setup --force succeeds" "0" "$RC"
_test_not_contains "--force regenerates the edited hook" "my custom step" "$(cat "$P/.muster/hooks/api/deploy.sh")"
_bk=$(ls -d "$P"/.muster/backup-* 2>/dev/null | head -1)
_test_file_exists "--force backs up the edited hook" "${_bk}/api/deploy.sh"
_test_contains "backup has the user's edit" "my custom step" "$(cat "${_bk}/api/deploy.sh" 2>/dev/null)"
_test_contains "tells the user about the backup" "Backed up your edited hooks" "$OUT"

# ────────────────────────────────────────
echo ""
echo "  Setup — Ctrl+C leaves no partial files"
# ────────────────────────────────────────

A="$TEST_TMP/atomic"
_mk_compose "$A"
RC=0
OUT=$(cd "$A" && MUSTER_TEST_SETUP_INTERRUPT=after-hooks "$MUSTER_BIN" setup --scan </dev/null 2>&1) || RC=$?
_test_eq "interrupted setup exits 130" "130" "$RC"
_test_contains "says nothing was written" "nothing was written" "$OUT"
_test "no muster.json after interrupt" test ! -f "$A/muster.json"
_test "no hooks after interrupt" test ! -d "$A/.muster/hooks"
_test "no staging dir after interrupt" bash -c "! ls -d '$A'/.muster-setup.* >/dev/null 2>&1"

# Interrupt during an update: existing files untouched
_run "$A" setup --scan
echo 'echo "keep me"' >> "$A/.muster/hooks/api/deploy.sh"
_cfg_before=$(cksum < "$A/muster.json")
_hook_before=$(cksum < "$A/.muster/hooks/api/deploy.sh")
printf '  worker:\n    build: .\n' >> "$A/docker-compose.yml"
RC=0
OUT=$(cd "$A" && MUSTER_TEST_SETUP_INTERRUPT=before-commit "$MUSTER_BIN" setup --scan --force </dev/null 2>&1) || RC=$?
_test_eq "interrupted update exits 130" "130" "$RC"
_test_eq "muster.json unchanged after interrupt" "$_cfg_before" "$(cksum < "$A/muster.json")"
_test_eq "hooks unchanged after interrupt" "$_hook_before" "$(cksum < "$A/.muster/hooks/api/deploy.sh")"
_test "new service not half-written" test ! -d "$A/.muster/hooks/worker"

# ────────────────────────────────────────
echo ""
echo "  Setup — names, empty projects, typos"
# ────────────────────────────────────────

N="$TEST_TMP/names"
mkdir -p "$N"
_run "$N" setup --stack bare --services "My API,my-api"
_test_eq "colliding names still set up" "0" "$RC"
_test_contains "sanitized key notice" "saved as 'my_api'" "$OUT"
_test_contains "collision notice" "renamed" "$OUT"
_test_eq "both services exist" "my_api,my_api_2" "$(jq -r '.services | keys | join(",")' "$N/muster.json")"

E="$TEST_TMP/empty"
mkdir -p "$E"
_run "$E" setup --scan
_test_eq "empty project --scan exits 1" "1" "$RC"
_test_contains "empty project is explained" "Nothing to deploy was detected" "$OUT"
_test_contains "empty project offers templates" "muster setup --stack bare --services app" "$OUT"

# Plain Python app (no framework): detected, not "Nothing to deploy"
P="$TEST_TMP/pyapp"
mkdir -p "$P"
echo 'requests' > "$P/requirements.txt"
printf 'PORT = 8000\n' > "$P/app.py"
_run "$P" setup --scan
_test_eq "plain Python app --scan exits 0" "0" "$RC"
_test_not_contains "plain Python app is deployable" "Nothing to deploy" "$OUT"
_test "plain Python app gets dev hooks" test -f "$P/.muster/hooks/pyapp/deploy.sh"
_test "dev deploy hook runs python3 app.py" grep -q "python3 app.py" "$P/.muster/hooks/pyapp/deploy.sh"

_test_eq "detected start command stored in muster.json" "python3 app.py" "$(jq -r '.services.pyapp.start' "$P/muster.json")"

# --cmd: one start command for deploy.sh and rollback.sh
C="$TEST_TMP/cmdapp"
mkdir -p "$C"
_run "$C" setup --stack dev --services web --cmd 'web=python3 server.py --port 9000'
_test_eq "setup --cmd exits 0" "0" "$RC"
_test_eq "--cmd stored as start" "python3 server.py --port 9000" "$(jq -r '.services.web.start' "$C/muster.json")"
_test "dev deploy.sh reads MUSTER_START_CMD" grep -q 'MUSTER_START_CMD' "$C/.muster/hooks/web/deploy.sh"
_test "dev rollback.sh reads MUSTER_START_CMD" grep -q 'MUSTER_START_CMD' "$C/.muster/hooks/web/rollback.sh"
_run "$C" setup --cmd 'web=python3 app.py'
_test_eq "--cmd alone updates an existing project" "0" "$RC"
_test_eq "--cmd in place rewrites start" "python3 app.py" "$(jq -r '.services.web.start' "$C/muster.json")"
_run "$C" status
_test_not_contains "--cmd in place keeps hooks approved" "approval" "$OUT"
_run "$C" setup --cmd 'nope=python3 x.py'
_test_eq "--cmd for an unknown service fails" "1" "$RC"
_run "$C" setup --cmd 'web'
_test_eq "--cmd without = fails" "1" "$RC"
_test_contains "--cmd without = explains" "svc=command" "$OUT"
# The command reaches the hooks: deploy.sh and rollback.sh run the same thing
_hook_env=$(cd "$C" && MUSTER_START_CMD='echo from-config' bash -c 'source .muster/hooks/web/deploy.sh' 2>&1 | head -1) || true
_test_contains "deploy.sh prefers MUSTER_START_CMD" "echo from-config" "$_hook_env"
(cd "$C" && bash .muster/hooks/web/cleanup.sh >/dev/null 2>&1) || true
_run "$C" setup --cmd "web=$(printf 'python3 a.py\nrm -rf x')"
_test_eq "--cmd with a newline fails" "1" "$RC"
_test_contains "--cmd with a newline explains" "single line" "$OUT"
_run "$C" setup --cmd "web=$(printf '%*s' 1100 '' | tr ' ' x)"
_test_eq "--cmd that is too long fails" "1" "$RC"

# ────────────────────────────────────────
echo ""
echo "  Setup — --deploy-cmd wraps an existing deploy script (#19)"
# ────────────────────────────────────────

D="$TEST_TMP/wrap"
_mk_compose "$D"
cat > "$D/k8s-deploy.sh" <<'SH'
#!/usr/bin/env bash
echo "deployed $1 cwd=$PWD root=$MUSTER_PROJECT_DIR" > deployed.txt
SH
chmod +x "$D/k8s-deploy.sh"
printf 'deploy:\n\t./k8s-deploy.sh api\n' > "$D/Makefile"

RC=0
OUT=$(cd "$D" && MUSTER_TOKEN="" "$MUSTER_BIN" setup --scan --dry-run </dev/null 2>&1) || RC=$?
_test_contains "dry run suggests the deploy script" "Found deploy script k8s-deploy.sh" "$OUT"
_test_contains "dry run suggests make deploy" '--deploy-cmd api="make deploy"' "$OUT"

_run "$D" setup --scan
_test_eq "scan with deploy scripts exits 0" "0" "$RC"
_test_contains "--scan reports the deploy script" "Found deploy script k8s-deploy.sh" "$OUT"
_test_eq "--scan never wires a deploy script" "null" "$(jq -r '.services.api.deploy_cmd' "$D/muster.json")"
_test_not_contains "--scan keeps the template deploy.sh" "MUSTER_DEPLOY_CMD" "$(cat "$D/.muster/hooks/api/deploy.sh")"

_run "$D" setup --deploy-cmd 'api=./k8s-deploy.sh api'
_test_eq "--deploy-cmd alone updates an existing project" "0" "$RC"
_test_eq "--deploy-cmd stored as deploy_cmd" "./k8s-deploy.sh api" "$(jq -r '.services.api.deploy_cmd' "$D/muster.json")"
_test "deploy.sh runs MUSTER_DEPLOY_CMD" grep -q 'exec bash -c "\$DEPLOY_CMD"' "$D/.muster/hooks/api/deploy.sh"
_test "deploy.sh has the project-root preamble" grep -qF '_root="${0%/.muster/hooks/*}"' "$D/.muster/hooks/api/deploy.sh"
_test "health.sh still from the compose template" grep -q 'docker\|curl\|nc ' "$D/.muster/hooks/api/health.sh"
_test_not_contains "other services keep their deploy.sh" "MUSTER_DEPLOY_CMD" "$(cat "$D/.muster/hooks/redis/deploy.sh")"
_run "$D" status
_test_not_contains "--deploy-cmd in place keeps hooks approved" "approval" "$OUT"

# The wrapper runs the command from the project root, whatever the cwd
mkdir -p "$D/sub"
(cd "$D/sub" && MUSTER_DEPLOY_CMD='./k8s-deploy.sh api' bash ../.muster/hooks/api/deploy.sh >/dev/null 2>&1) || true
_test_contains "wrapper runs the script from the project root" "deployed api cwd=$(cd "$D" && pwd)" "$(cat "$D/deployed.txt" 2>/dev/null)"
RC=0
OUT=$(cd "$D" && MUSTER_DEPLOY_CMD='' bash .muster/hooks/api/deploy.sh 2>&1) || RC=$?
_test_eq "wrapper fails without a command" "1" "$RC"
_test_contains "wrapper names the fix" "muster setup --deploy-cmd api=" "$OUT"

# An edited deploy.sh is backed up before the wrapper replaces it
echo '# my edit' >> "$D/.muster/hooks/api/deploy.sh"
_run "$D" setup --deploy-cmd 'api=make deploy'
_test_eq "--deploy-cmd over an edited deploy.sh exits 0" "0" "$RC"
_test_eq "--deploy-cmd replaces the value" "make deploy" "$(jq -r '.services.api.deploy_cmd' "$D/muster.json")"
_test_contains "edited deploy.sh is backed up" "Backed up your edited hooks" "$OUT"
_test_not_contains "wrapper replaced the edited deploy.sh" "# my edit" "$(cat "$D/.muster/hooks/api/deploy.sh")"

_run "$D" setup --deploy-cmd 'nope=./x.sh'
_test_eq "--deploy-cmd for an unknown service fails" "1" "$RC"
_test_contains "unknown service named once" "Unknown service: nope" "$OUT"
_test_eq "unknown service error printed once" "1" "$(printf '%s\n' "$OUT" | grep -c 'Unknown service: nope')"
_run "$D" setup --deploy-cmd "api=$(printf './a.sh\n./b.sh')"
_test_eq "--deploy-cmd with a newline fails" "1" "$RC"
_test_contains "--deploy-cmd with a newline explains" "single line" "$OUT"
_run "$D" setup --deploy-cmd 'api'
_test_eq "--deploy-cmd without = fails" "1" "$RC"

# Non-interactive setup with --deploy-cmd generates the wrapper directly
W="$TEST_TMP/wrapk8s"
mkdir -p "$W"
_mock_cmd kubectl 'exit 1'
_run "$W" setup --stack k8s --services api,redis --deploy-cmd 'api=./k8s-deploy.sh api'
_test_eq "k8s setup with --deploy-cmd exits 0" "0" "$RC"
_test_eq "k8s: deploy_cmd stored" "./k8s-deploy.sh api" "$(jq -r '.services.api.deploy_cmd' "$W/muster.json")"
_test "k8s: deploy.sh is the wrapper" grep -q 'MUSTER_DEPLOY_CMD' "$W/.muster/hooks/api/deploy.sh"
_test "k8s: health.sh is rollout status" grep -q 'rollout status' "$W/.muster/hooks/api/health.sh"
_test "k8s: rollback.sh is rollout undo" grep -q 'rollout undo' "$W/.muster/hooks/api/rollback.sh"
_test "k8s: logs.sh is kubectl logs" grep -q 'kubectl logs' "$W/.muster/hooks/api/logs.sh"
_test_not_contains "k8s: redis keeps its template" "MUSTER_DEPLOY_CMD" "$(cat "$W/.muster/hooks/redis/deploy.sh")"

# Hooks run from the project root with MUSTER_PROJECT_DIR, even from a subdir
B="$TEST_TMP/wrapbare"
mkdir -p "$B/sub"
cp "$D/k8s-deploy.sh" "$B/"
_run "$B" setup --stack bare --services api --health api=none --deploy-cmd 'api=./k8s-deploy.sh api'
_test_eq "bare setup with --deploy-cmd exits 0" "0" "$RC"
_run "$B/sub" deploy api
_test_eq "deploy via the wrapper from a subdir exits 0" "0" "$RC"
_test_contains "deploy ran the script from the root with MUSTER_PROJECT_DIR" \
  "deployed api cwd=$(cd "$B" && pwd) root=$(cd "$B" && pwd)" "$(cat "$B/deployed.txt" 2>/dev/null)"

_run "$E" setup --updat
_test_contains "setup flag typo suggests the flag" "Did you mean: --update?" "$OUT"

# Compose v1 only: hooks adapted
V="$TEST_TMP/v1"
_mk_compose "$V"
_mock_cmd docker 'if [[ "$1" == "compose" ]]; then echo "docker: unknown command: docker compose" >&2; exit 1; fi; exit 0'
_mock_cmd docker-compose 'exit 0'
_run "$V" setup --scan
_test_contains "v1-only: notice shown" "docker-compose (v1)" "$OUT"
_test_not_contains "v1-only: hooks use docker-compose" "docker compose " "$(cat "$V/.muster/hooks/api/deploy.sh")"
_mock_cmd docker 'exit 0'
rm -f "${MOCK_BIN:?}/docker-compose"

# ────────────────────────────────────────
echo ""
echo "  Setup — interactive re-run menu (TTY)"
# ────────────────────────────────────────

if command -v python3 >/dev/null 2>&1; then
  _out=$(python3 "$SCRIPT_DIR/pty_drive.py" "$P" 20 "What do you want to do?=>" "Choose [1-3]:=>3\n" -- "$MUSTER_BIN" --minimal setup 2>&1) || true
  _test_contains "offers Update (keep my changes)" "Update (keep my changes)" "$_out"
  _test_contains "offers Start over" "Start over" "$_out"
  _test_contains "Cancel changes nothing" "nothing changed" "$_out"

  # Fresh project with a deploy script: the wizard offers it per app service
  I="$TEST_TMP/wizard-wrap"
  _mk_compose "$I"
  printf '#!/usr/bin/env bash\necho hi\n' > "$I/k8s-deploy.sh"
  _out=$(python3 "$SCRIPT_DIR/pty_drive.py" "$I" 25 "Choose [1-3]:=>1\n" "Choose [1-2]:=>1\n" \
    -- "$MUSTER_BIN" --minimal setup 2>&1) || true
  _test_contains "wizard asks about the deploy script" "Found deploy script k8s-deploy.sh — use it for api?" "$_out"
  _test_eq "wizard yes stores deploy_cmd" "./k8s-deploy.sh" "$(jq -r '.services.api.deploy_cmd' "$I/muster.json" 2>/dev/null)"
  _test "wizard yes writes the wrapper deploy.sh" grep -q 'MUSTER_DEPLOY_CMD' "$I/.muster/hooks/api/deploy.sh"
  _test_eq "wizard doesn't ask for infra services" "null" "$(jq -r '.services.redis.deploy_cmd' "$I/muster.json" 2>/dev/null)"
fi

_test_summary
