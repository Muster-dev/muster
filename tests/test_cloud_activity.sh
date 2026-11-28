#!/usr/bin/env bash
# tests/test_cloud_activity.sh — deploy activity reporting to Fleet Cloud
# (lib/core/activity.sh, muster cloud activity / notify test) against a mock
# dashboard API (tests/fixtures/mock_activity.py).
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test_helpers.sh"

if ! command -v python3 >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  echo "  (skipped: needs python3, jq and git)"
  exit 0
fi

TMP=$(mktemp -d)
API_PID=""
cleanup() {
  [[ -n "$API_PID" ]] && kill "$API_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

export HOME="$TMP/home"
mkdir -p "$HOME" "$TMP/p"
export MUSTER_CLOUD_NO_KEYCHAIN=1 MUSTER_NO_VERIFY=true NO_COLOR=1 MUSTER_APPROVE_HOOKS=1 MUSTER_NO_BROWSER=1
# This suite decides the CI / source environment itself
unset CI GITHUB_ACTIONS GITLAB_CI BUILDKITE CIRCLECI JENKINS_URL MUSTER_DEPLOY_SOURCE MUSTER_MCP MUSTER_ASK \
  MUSTER_CLIENT_UI MUSTER_CLOUD_TOKEN MUSTER_CLOUD_ACTIVITY MUSTER_DEBUG MUSTER_NONINTERACTIVE

M="$MUSTER_ROOT/bin/muster"
LOG="$TMP/requests.log"
TOKEN="mst_cli_testtoken123"

cd "$TMP/p"
git init -q .
git -c user.email=t@example.test -c user.name="Test Deployer" commit -q --allow-empty -m init
git config user.name "Test Deployer"
"$M" setup --services api,web --stack bare --health api=none --health web=none --name demo --force >/dev/null 2>&1
for s in api web; do
  # Hooks print a secret and a path: neither may reach the dashboard
  printf '#!/usr/bin/env bash\necho "%s deployed DB_PASSWORD=hunter2hunter2 from %s"\n' "$s" "$TMP/p" >".muster/hooks/$s/deploy.sh"
  printf '#!/usr/bin/env bash\necho "%s rolled back"\n' "$s" >".muster/hooks/$s/rollback.sh"
  printf '#!/usr/bin/env bash\necho "%s restarted"\n' "$s" >".muster/hooks/$s/restart.sh"
  chmod +x ".muster/hooks/$s/"*.sh
done
SHA=$(git rev-parse --short HEAD)
BRANCH=$(git rev-parse --abbrev-ref HEAD)
QUEUE="$HOME/.muster/activity-queue"

login() {
  mkdir -p "$HOME/.muster/tokens"
  printf '{"tokens":{"default":"%s"}}\n' "$TOKEN" >"$HOME/.muster/tokens/cloud.json"
  chmod 600 "$HOME/.muster/tokens/cloud.json"
  # What muster cloud login records (the token itself lives in the keychain/file)
  "$M" settings --global >/dev/null 2>&1 || true
  jq '.cloud.token_ref = "default"' "$HOME/.muster/settings.json" >"$HOME/.muster/settings.tmp" &&
    mv "$HOME/.muster/settings.tmp" "$HOME/.muster/settings.json"
}
logout() {
  "$M" cloud logout >/dev/null 2>&1 || true
}

start_api() {
  local mode="${1:-ok}"
  stop_api
  PORT=$((20000 + RANDOM % 20000))
  MODE="$mode" python3 "$SCRIPT_DIR/fixtures/mock_activity.py" "$PORT" "$LOG" &
  API_PID=$!
  disown "$API_PID" 2>/dev/null || true
  export MUSTER_CLOUD_API="http://127.0.0.1:${PORT}"
  local _i
  for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    curl -s -o /dev/null "http://127.0.0.1:${PORT}/healthz" && { : >"$LOG"; return 0; }
    sleep 0.2
  done
  return 1
}
stop_api() {
  [[ -n "$API_PID" ]] && kill "$API_PID" 2>/dev/null || true
  API_PID=""
}
# A port with nothing listening (connection refused at once)
api_down() {
  stop_api
  export MUSTER_CLOUD_API="http://127.0.0.1:1"
}
posts() { grep -c '"path": "/api/activity"' "$LOG" 2>/dev/null || true; }
last_body() { grep '"path": "/api/activity"' "$LOG" | tail -1 | jq -c '.body'; }
queue_count() { ls "$QUEUE"/*.json 2>/dev/null | wc -l | tr -d ' '; }
reset_log() { : >"$LOG"; }

export MUSTER_ACTIVITY_SYNC=1
login

# ── Event shape ──
echo "  Deploy event"
start_api ok
out=$("$M" deploy api web </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "deploy exits 0" "0" "$rc"
_test_eq "one event per deploy" "1" "$(posts)"
req=$(grep '"path": "/api/activity"' "$LOG" | tail -1)
body=$(last_body)
_test_eq "bearer token" "Bearer ${TOKEN}" "$(printf '%s' "$req" | jq -r '.auth')"
_test "official client header" bash -c '[[ "$1" =~ ^muster-cli/[0-9A-Za-z.+-]+\ \((macOS|Linux|FreeBSD|Windows|unknown)\;\ bash\ [0-9]+\.[0-9]+\)$ ]]' _ "$(printf '%s' "$req" | jq -r '.client')"
_test_eq "json content type" "application/json" "$(printf '%s' "$req" | jq -r '.content_type')"
_test_eq "schema v1" "1" "$(printf '%s' "$body" | jq '.v')"
_test "id is a uuid" bash -c '[[ "$1" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]' _ "$(printf '%s' "$body" | jq -r '.id')"
_test "ts is RFC3339 UTC" bash -c '[[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]' _ "$(printf '%s' "$body" | jq -r '.ts')"
_test_eq "action" "deploy" "$(printf '%s' "$body" | jq -r '.action')"
_test_eq "result" "success" "$(printf '%s' "$body" | jq -r '.result')"
_test_eq "project" "demo" "$(printf '%s' "$body" | jq -r '.project')"
_test_eq "services in order" "api,web" "$(printf '%s' "$body" | jq -r '[.services[].name] | join(",")')"
_test_eq "service results" "success,success" "$(printf '%s' "$body" | jq -r '[.services[].result] | join(",")')"
_test_eq "service health" "disabled" "$(printf '%s' "$body" | jq -r '.services[0].health')"
_test_eq "service duration is a number" "number" "$(printf '%s' "$body" | jq -r '.services[0].duration_s | type')"
_test_eq "service keys" "duration_s,health,image,name,result,strategy,version" "$(printf '%s' "$body" | jq -r '.services[0] | keys | join(",")')"
_test_eq "top-level keys" "action,actor,branch,ci,commit,duration_s,host,id,project,result,server,services,source,ts,v" "$(printf '%s' "$body" | jq -r 'keys | join(",")')"
_test_eq "commit" "$SHA" "$(printf '%s' "$body" | jq -r '.commit')"
_test_eq "branch" "$BRANCH" "$(printf '%s' "$body" | jq -r '.branch')"
_test_eq "actor (git user.name)" "Test Deployer" "$(printf '%s' "$body" | jq -r '.actor')"
_test_eq "source cli" "cli" "$(printf '%s' "$body" | jq -r '.source')"
_test_eq "ci null outside CI" "null" "$(printf '%s' "$body" | jq -c '.ci')"
_test "host set" bash -c '[[ -n "$1" && "$1" != null ]]' _ "$(printf '%s' "$body" | jq -r '.host')"
_test_eq "server defaults to host" "$(printf '%s' "$body" | jq -r '.host')" "$(printf '%s' "$body" | jq -r '.server')"
_test_contains "first post prints the notice" "Deploy activity is shared with your Fleet Cloud account" "$out"
_test_contains "notice says how to turn it off" "muster settings --global cloud.activity off" "$out"

echo "  No logs, secrets or paths"
raw=$(grep '"path": "/api/activity"' "$LOG" | tail -1)
_test_not_contains "no hook output" "deployed DB_PASSWORD" "$raw"
_test_not_contains "no secret" "hunter2hunter2" "$raw"
_test_not_contains "no project path" "$TMP" "$raw"
_test_not_contains "no home path" "$HOME" "$raw"
_test_not_contains "no token in body" "$TOKEN" "$(printf '%s' "$raw" | jq -c '.body')"

out=$("$M" deploy api </dev/null 2>&1)
_test_not_contains "notice only once" "Deploy activity is shared" "$out"

echo "  Failed deploy"
reset_log
printf '#!/usr/bin/env bash\necho boom\nexit 3\n' >".muster/hooks/web/deploy.sh"
"$M" deploy web </dev/null >/dev/null 2>&1 && rc=0 || rc=$?
_test_eq "failed deploy still exits 1" "1" "$rc"
body=$(last_body)
_test_eq "result failed" "failed" "$(printf '%s' "$body" | jq -r '.result')"
_test_eq "service failed" "failed" "$(printf '%s' "$body" | jq -r '.services[0].result')"
printf '#!/usr/bin/env bash\necho "web deployed"\n' >".muster/hooks/web/deploy.sh"
"$M" hooks approve --yes >/dev/null 2>&1 || true

echo "  Rollback and restart"
reset_log
"$M" rollback api </dev/null >/dev/null 2>&1 && rc=0 || rc=$?
_test_eq "rollback exits 0" "0" "$rc"
body=$(last_body)
_test_eq "rollback action" "rollback" "$(printf '%s' "$body" | jq -r '.action')"
_test_eq "rollback service" "api:success" "$(printf '%s' "$body" | jq -r '.services[0] | .name + ":" + .result')"
reset_log
"$M" restart web </dev/null >/dev/null 2>&1 && rc=0 || rc=$?
_test_eq "restart exits 0" "0" "$rc"
body=$(last_body)
_test_eq "restart action" "restart" "$(printf '%s' "$body" | jq -r '.action')"
_test_eq "restart service" "web" "$(printf '%s' "$body" | jq -r '.services[0].name')"

# ── Opt-out paths ──
echo "  Opt-outs"
reset_log
"$M" deploy api --dry-run </dev/null >/dev/null 2>&1 || true
_test_eq "dry run sends nothing" "0" "$(posts)"
MUSTER_CLOUD_ACTIVITY=0 "$M" deploy api </dev/null >/dev/null 2>&1
_test_eq "MUSTER_CLOUD_ACTIVITY=0 sends nothing" "0" "$(posts)"
"$M" settings --global cloud.activity off >/dev/null 2>&1
_test_eq "global setting stored" "off" "$(jq -r '.cloud.activity' "$HOME/.muster/settings.json")"
"$M" deploy api </dev/null >/dev/null 2>&1
_test_eq "cloud.activity off sends nothing" "0" "$(posts)"
st=$("$M" cloud status </dev/null 2>&1) || true
_test_contains "status shows activity off" "Activity: off" "$st"
"$M" settings --global cloud.activity on >/dev/null 2>&1
out=$("$M" settings --global cloud.activity maybe 2>&1) && rc=0 || rc=$?
_test_eq "bad value rejected" "1" "$rc"
cp muster.json muster.json.bak
jq '.cloud = {activity: false}' muster.json.bak >muster.json
"$M" deploy api </dev/null >/dev/null 2>&1
_test_eq "muster.json cloud.activity false sends nothing" "0" "$(posts)"
mv muster.json.bak muster.json
logout
"$M" deploy api </dev/null >/dev/null 2>&1
_test_eq "not signed in sends nothing" "0" "$(posts)"
_test_eq "not signed in queues nothing" "0" "$(queue_count)"
_test_eq "not signed in writes no run file" "0" "$(ls -a "$QUEUE" 2>/dev/null | grep -c '^\.run-' || true)"
st=$("$M" cloud status </dev/null 2>&1) || true
_test_contains "status shows off when logged out" "off (not logged in)" "$st"
login
MUSTER_CLOUD_TOKEN="$TOKEN" "$M" deploy api </dev/null >/dev/null 2>&1
_test_eq "MUSTER_CLOUD_TOKEN counts as signed in" "1" "$(posts)"
st=$("$M" cloud status </dev/null 2>&1) || true
_test_contains "status shows activity on" "Activity: on" "$st"

# ── Queue + flush ──
echo "  Offline queue"
api_down
t0=$(date +%s)
"$M" deploy api </dev/null >/dev/null 2>&1 && rc=0 || rc=$?
t1=$(date +%s)
_test_eq "deploy succeeds with the API down" "0" "$rc"
_test "API down adds little time" bash -c '(( $1 - $2 < 8 ))' _ "$t1" "$t0"
_test_eq "event queued" "1" "$(queue_count)"
_test_eq "queue dir 0700" "700" "$(_file_mode "$QUEUE")"
_test_eq "queued file 0600" "600" "$(_file_mode "$(ls "$QUEUE"/*.json | head -1)")"
_test_not_contains "queued event has no token" "$TOKEN" "$(cat "$QUEUE"/*.json)"
st=$("$M" cloud status </dev/null 2>&1) || true
_test_contains "status shows queued count" "1 event(s) waiting" "$st"
"$M" restart api </dev/null >/dev/null 2>&1
_test_eq "second offline event queued" "2" "$(queue_count)"
start_api ok
"$M" deploy web </dev/null >/dev/null 2>&1
_test_eq "next post flushes the queue" "3" "$(posts)"
_test_eq "queue empty after flush" "0" "$(queue_count)"
_test_eq "flushed oldest first" "deploy,restart,deploy" "$(grep '"path": "/api/activity"' "$LOG" | jq -r '.body.action' | paste -sd, -)"

echo "  Queue cap"
api_down
for _ in 1 2 3 4; do MUSTER_ACTIVITY_QUEUE_MAX=3 "$M" restart api </dev/null >/dev/null 2>&1; done
_test_eq "queue keeps at most MAX events" "3" "$(queue_count)"
rm -f "$QUEUE"/*.json

echo "  Server answers"
start_api error
"$M" restart api </dev/null >/dev/null 2>&1
_test_eq "5xx keeps the event queued" "1" "$(queue_count)"
start_api pro
"$M" restart api </dev/null >/dev/null 2>&1
_test_eq "402 drops events (no retry loop)" "0" "$(queue_count)"
start_api missing
"$M" restart api </dev/null >/dev/null 2>&1
_test_eq "404 drops events" "0" "$(queue_count)"

echo "  Non-blocking"
api_down
unset MUSTER_ACTIVITY_SYNC
t0=$(date +%s)
out=$("$M" deploy api </dev/null 2>&1 | cat) && rc=0 || rc=$?
t1=$(date +%s)
_test "background send doesn't hold the output pipe" bash -c '(( $1 - $2 < 6 ))' _ "$t1" "$t0"
_test_not_contains "no error output when offline" "curl" "$out"
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ "$(queue_count)" == "1" ]] && break; sleep 0.3; done
_test_eq "background sender queued it" "1" "$(queue_count)"
start_api ok
"$M" restart api </dev/null >/dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [[ "$(posts)" == "2" ]] && break; sleep 0.3; done
_test_eq "background sender delivers and flushes" "2" "$(posts)"
export MUSTER_ACTIVITY_SYNC=1

# ── Source detection ──
echo "  Source"
reset_log
GITHUB_ACTIONS=true GITHUB_REPOSITORY=acme/app GITHUB_RUN_ID=42 GITHUB_SERVER_URL=https://github.com GITHUB_REF_NAME=release \
  "$M" restart api </dev/null >/dev/null 2>&1
body=$(last_body)
_test_eq "source ci" "ci" "$(printf '%s' "$body" | jq -r '.source')"
_test_eq "ci provider" "github" "$(printf '%s' "$body" | jq -r '.ci.provider')"
_test_eq "ci run url" "https://github.com/acme/app/actions/runs/42" "$(printf '%s' "$body" | jq -r '.ci.run_url')"
_test_eq "CI branch from GITHUB_REF_NAME" "release" "$(printf '%s' "$body" | jq -r '.branch')"
reset_log
MUSTER_DEPLOY_SOURCE=mcp "$M" restart api </dev/null >/dev/null 2>&1
_test_eq "source mcp" "mcp" "$(last_body | jq -r '.source')"
reset_log
MUSTER_MCP=1 "$M" restart api </dev/null >/dev/null 2>&1
_test_eq "MUSTER_MCP marker" "mcp" "$(last_body | jq -r '.source')"
reset_log
MUSTER_DEPLOY_SOURCE=assistant "$M" restart api </dev/null >/dev/null 2>&1
_test_eq "source assistant" "assistant" "$(last_body | jq -r '.source')"
reset_log
MUSTER_CLIENT_UI=muster-tui "$M" restart api </dev/null >/dev/null 2>&1
_test_eq "source tui" "tui" "$(last_body | jq -r '.source')"
_test_contains "muster-mcp sets MUSTER_MCP for its muster calls" "MUSTER_MCP=1" "$(cat "$MUSTER_ROOT/bin/muster-mcp")"

# ── Redaction (unit) ──
echo "  Redaction"
red=$(cd "$TMP/p" && MUSTER_ROOT="$MUSTER_ROOT" CONFIG_FILE="$TMP/p/muster.json" bash -c '
  source "$MUSTER_ROOT/lib/core/colors.sh"; source "$MUSTER_ROOT/lib/core/logger.sh"
  source "$MUSTER_ROOT/lib/core/utils.sh"; source "$MUSTER_ROOT/lib/core/config.sh"
  source "$MUSTER_ROOT/lib/core/activity.sh"
  _ACT_T0=$(date +%s)
  svcs=$(printf "api\tdeployed\t3\tghp_abcdefghijklmnopqrstuvwxyz0123\t10.1.2.3:5000/app:v1\trolling\thealthy\nweb\tfailed\t1\t/home/me/build\tregistry.example.test/web@sha256:abc\tcanary\t-\nx\tok\t\tv1\nline\nbreak\t\t\t\t\t\t\n")
  _activity_build "" deploy 1 "$svcs"
')
_test_eq "redacted event is JSON" "object" "$(printf '%s' "$red" | jq -r 'type')"
_test_not_contains "GitHub token masked" "ghp_abcdefghij" "$red"
_test_not_contains "IP masked" "10.1.2.3" "$red"
_test_contains "IP replaced" "‹ip›:5000/app:v1" "$red"
_test_not_contains "path masked" "/home/me" "$red"
_test_eq "image without secrets kept" "registry.example.test/web@sha256:abc" "$(printf '%s' "$red" | jq -r '.services[1].image')"
_test_eq "health '-' becomes null" "null" "$(printf '%s' "$red" | jq -r '.services[1].health')"
_test_eq "failed rc gives failed result" "failed" "$(printf '%s' "$red" | jq -r '.result')"

# ── Fleet: one event per server ──
echo "  Fleet events"
start_api ok
(cd "$TMP/p" && MUSTER_ROOT="$MUSTER_ROOT" CONFIG_FILE="$TMP/p/muster.json" bash -c '
  source "$MUSTER_ROOT/lib/core/colors.sh"; source "$MUSTER_ROOT/lib/core/logger.sh"
  source "$MUSTER_ROOT/lib/core/utils.sh"; source "$MUSTER_ROOT/lib/core/config.sh"
  source "$MUSTER_ROOT/lib/commands/history.sh"
  _activity_begin deploy
  _history_log_event "fleet:prod-1" deploy ok ""
  ( _history_log_event "fleet:prod-2" deploy failed "" )
  _activity_finish deploy 1
  _activity_begin restart
  _activity_note api restart ok "" "" "" prod-1
  _activity_note web restart failed "" "" "" prod-1
  _activity_finish restart 1
  _activity_begin rollback
  _activity_finish rollback 0
') >/dev/null 2>&1
_test_eq "fleet: one event per server, nothing for an empty run" "3" "$(posts)"
fl=$(grep '"path": "/api/activity"' "$LOG" | jq -c '.body')
_test_eq "fleet servers" "prod-1,prod-2,prod-1" "$(printf '%s\n' "$fl" | jq -r '.server' | paste -sd, -)"
_test_eq "fleet per-server results" "success,failed,failed" "$(printf '%s\n' "$fl" | jq -r '.result' | paste -sd, -)"
_test_eq "fleet deploy has no service list" "0" "$(printf '%s\n' "$fl" | head -1 | jq '.services | length')"
_test_eq "fleet restart lists services" "api:success,web:failed" "$(printf '%s\n' "$fl" | tail -1 | jq -r '[.services[] | .name + ":" + .result] | join(",")')"
_test_eq "run file cleaned up" "0" "$(ls -a "$QUEUE" | grep -c '^\.run-' || true)"

# ── muster cloud activity ──
echo "  cloud activity"
start_api ok
"$M" restart api </dev/null >/dev/null 2>&1
"$M" deploy web </dev/null >/dev/null 2>&1
out=$("$M" cloud activity </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "activity exits 0" "0" "$rc"
_test_contains "lists the deploy" "deploy" "$out"
_test_contains "lists the restart" "restart" "$out"
_test_contains "shows project" "demo" "$out"
grep '"method": "GET"' "$LOG" | grep -q 'limit=20' && rc=0 || rc=1
_test_eq "default limit 20" "0" "$rc"
API_T=$("$M" auth create act --scope admin 2>/dev/null | awk '/Token:/{print $2}')
out=$(MUSTER_TOKEN="$API_T" "$M" cloud activity --json --limit 5 </dev/null 2>/dev/null) && rc=0 || rc=$?
_test_eq "activity --json exits 0" "0" "$rc"
_test_eq "--json events array" "2" "$(printf '%s' "$out" | jq '.events | length')"
_test_eq "--json newest first" "deploy" "$(printf '%s' "$out" | jq -r '.events[0].action')"
_test_eq "--json next_cursor" "null" "$(printf '%s' "$out" | jq -c '.next_cursor')"
out=$("$M" cloud activity --limit 0 </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "bad --limit exits 1" "1" "$rc"
start_api pro
out=$("$M" cloud activity </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "402 exits 1" "1" "$rc"
_test_contains "402 upsell" "part of Muster Pro" "$out"
_test_contains "402 upgrade link" "https://cloud.example.test/billing" "$out"
out=$(MUSTER_TOKEN="$API_T" "$M" cloud activity --json </dev/null 2>/dev/null) && rc=0 || rc=$?
_test_eq "402 --json error code" "pro_required" "$(printf '%s' "$out" | jq -r '.error')"
start_api missing
out=$("$M" cloud activity </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "404 handled gracefully" "doesn't support activity yet" "$out"
logout
out=$("$M" cloud activity </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "logged out says how to log in" "muster cloud login" "$out"
login

# ── muster cloud notify test ──
echo "  cloud notify test"
start_api ok
out=$("$M" cloud notify test </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "notify test exits 0" "0" "$rc"
_test_contains "notify confirms" "Test alert sent" "$out"
_test_contains "notify lists channels" "#deploys" "$out"
_test_contains "notify shows channel failure" "failed: bounced" "$out"
_test_eq "notify posts to /api/alerts/test" "1" "$(grep -c '"path": "/api/alerts/test"' "$LOG" || true)"
_test "notify sends the client header" bash -c 'grep "/api/alerts/test" "$1" | grep -q "muster-cli/"' _ "$LOG"
out=$(MUSTER_TOKEN="$API_T" "$M" cloud notify test --json </dev/null 2>/dev/null) && rc=0 || rc=$?
_test_eq "notify --json channels" "2" "$(printf '%s' "$out" | jq '.channels | length')"
start_api pro
out=$("$M" cloud notify test </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "notify 402 exits 1" "1" "$rc"
_test_contains "notify 402 upsell" "Alerts are part of Muster Pro" "$out"
_test_contains "notify 402 upgrade link" "Upgrade at https://cloud.example.test/billing" "$out"
start_api missing
out=$("$M" cloud notify test </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "notify 404 graceful" "doesn't support alerts yet" "$out"
start_api nochannels
out=$("$M" cloud notify test </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "notify without channels" "No alert channels are set up" "$out"
out=$("$M" cloud --help 2>&1)
_test_contains "help lists activity" "activity [--json] [--limit N]" "$out"
_test_contains "help lists notify test" "notify test" "$out"

echo ""
printf '  %d/%d tests passed\n' "$PASS" "$TOTAL"
[[ "$FAIL" -eq 0 ]]
