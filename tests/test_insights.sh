#!/usr/bin/env bash
# tests/test_insights.sh — deploy phase timing (lib/core/perf.sh), insights
# stats/rules (lib/core/insights.sh) and rendering (lib/commands/insights.sh)
set -eo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test_helpers.sh"
command -v jq >/dev/null 2>&1 || { echo "  (skipped: needs jq)"; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" MUSTER_NO_VERIFY=true NO_COLOR=1 MUSTER_APPROVE_HOOKS=1
unset FORCE_COLOR MUSTER_ASCII
mkdir -p "$HOME"
M="$MUSTER_ROOT/bin/muster"
NOW=$(date +%s)
DAY=86400

_ts() { date -r "$1" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -d "@$1" '+%Y-%m-%d %H:%M:%S'; }
# _ev FILE AGO_SECONDS SERVICE ACTION STATUS [extra-json-fields]
_ev() {
  printf '{"ts":"%s","service":"%s","action":"%s","status":"%s","commit":""%s}\n' \
    "$(_ts $(( NOW - $2 )))" "$3" "$4" "$5" "${6:+,$6}" >> "$1"
}
# _ok FILE AGO SERVICE DURATION [phases-json] [extra]
_ok() {
  local ph="${5:-}"
  [[ -z "$ph" ]] && ph="{\"hook\":$4,\"total\":$4}"
  _ev "$1" "$2" "$3" deploy ok "\"duration\":$4,\"exit_code\":0,\"phases\":${ph}${6:+,$6}"
}

_new_project() {
  local p="$TMP/$1"
  mkdir -p "$p"
  (cd "$p" && "$M" setup --services "$2" --stack bare --name "$1" --force >/dev/null 2>&1)
  mkdir -p "$p/.muster/logs"
  : > "$p/.muster/logs/deploy-events.log"
  printf '%s' "$p"
}

# Run insights library functions inside a project (no auth, no TTY)
_lib() {
  local dir="$1"; shift
  (cd "$dir" && MUSTER_ROOT="$MUSTER_ROOT" bash -c '
    source "$MUSTER_ROOT/lib/core/colors.sh"; source "$MUSTER_ROOT/lib/core/logger.sh"
    source "$MUSTER_ROOT/lib/core/utils.sh"; source "$MUSTER_ROOT/lib/core/config.sh"
    CONFIG_FILE="$PWD/muster.json"
    source "$MUSTER_ROOT/lib/core/perf.sh"; source "$MUSTER_ROOT/lib/core/insights.sh"
    eval "$1"' _ "$*")
}

T=""
_token() {
  [[ -n "$T" ]] && return 0
  T=$(cd "$1" && "$M" auth create t --scope admin 2>/dev/null | awk '/Token:/{print $2}')
}

# ═══════════════════════════════════════════════════════════════
echo "  Stats: median, p95, trend, MTTR, rollbacks, frequency"
# ═══════════════════════════════════════════════════════════════
P=$(_new_project stats api,worker)
L="$P/.muster/logs/deploy-events.log"
# previous period (31-60 days ago): api 10s, 10s
_ok "$L" $(( 45 * DAY )) api 10
_ok "$L" $(( 40 * DAY )) api 10
# current period: 10 20 30 40 100 → median 30, p95 100
_ok "$L" $(( 20 * DAY )) api 10 '' '"commit":"aaa"'
_ok "$L" $(( 15 * DAY )) api 20
_ok "$L" $(( 10 * DAY )) api 30
_ok "$L" $(( 5 * DAY )) api 40
_ok "$L" $(( 1 * DAY )) api 100
# worker: incident 1 (fail → ok 600s later), incident 2 (fail, fail → ok 1000s later)
_ev "$L" $(( 9 * DAY )) worker deploy failed '"duration":5,"failed_phase":"hook","phases":{"hook":5,"total":5}'
_ok "$L" $(( 9 * DAY - 600 )) worker 8
_ev "$L" $(( 4 * DAY )) worker deploy failed '"duration":5,"failed_phase":"hook","phases":{"hook":5,"total":5}'
_ev "$L" $(( 4 * DAY - 100 )) worker deploy failed '"duration":5,"failed_phase":"hook","phases":{"hook":5,"total":5}'
_ok "$L" $(( 4 * DAY - 1000 )) worker 8
_ev "$L" $(( 2 * DAY )) worker rollback ok
_ev "$L" $(( 2 * DAY - 10 )) worker rollback ok '"strategy":"canary","snapshot":true'
_ev "$L" $(( 2 * DAY - 20 )) worker deploy cancelled
# a legacy line and a fleet event are ignored
printf '2026-01-15 12:00:00|api|deploy|ok|def5678\n' >> "$L"
_ev "$L" $(( 3 * DAY )) "fleet:box1" deploy ok

J=$(_lib "$P" '_insights_json "$PWD" 30')
_test_eq "api median" "30" "$(printf '%s' "$J" | jq '.services[] | select(.service == "api") | .median_seconds')"
_test_eq "api p95 (nearest rank)" "100" "$(printf '%s' "$J" | jq '.services[] | select(.service == "api") | .p95_seconds')"
_test_eq "api previous median" "10" "$(printf '%s' "$J" | jq '.services[] | select(.service == "api") | .previous_median_seconds')"
_test_eq "api trend +200%" "200" "$(printf '%s' "$J" | jq '.services[] | select(.service == "api") | .trend_pct')"
_test_eq "api sparkline data oldest first" "[10,20,30,40,100]" "$(printf '%s' "$J" | jq -c '.services[] | select(.service == "api") | .durations')"
_test_eq "worker MTTR averages incidents (600, 1000)" "800" "$(printf '%s' "$J" | jq '.services[] | select(.service == "worker") | .mttr_seconds')"
_test_eq "worker incidents (a failure streak is one)" "2" "$(printf '%s' "$J" | jq '.services[] | select(.service == "worker") | .incidents')"
_test_eq "rollout snapshot not a rollback" "1" "$(printf '%s' "$J" | jq '.services[] | select(.service == "worker") | .rollbacks')"
_test_eq "worker success rate 2/5" "0.4" "$(printf '%s' "$J" | jq '.services[] | select(.service == "worker") | .success_rate')"
_test_eq "cancelled counted apart" "1" "$(printf '%s' "$J" | jq '.services[] | select(.service == "worker") | .cancelled')"
_test_eq "deploys per week" "1.2" "$(printf '%s' "$J" | jq '.services[] | select(.service == "api") | .per_week')"
_test_eq "summary deploys (fleet + legacy excluded)" "10" "$(printf '%s' "$J" | jq '.summary.deploys')"
_test_eq "summary total seconds (incl. failures)" "231" "$(printf '%s' "$J" | jq '.summary.total_seconds')"
_test_eq "fastest service" "worker" "$(printf '%s' "$J" | jq -r '.summary.fastest.service')"
_test_eq "slowest service" "api" "$(printf '%s' "$J" | jq -r '.summary.slowest.service')"
_test_eq "weekly buckets for 30 days" "5" "$(printf '%s' "$J" | jq '.summary.weekly | length')"
_test_eq "service filter" "api" "$(_lib "$P" '_insights_json "$PWD" 30 api' | jq -r '[.services[].service] | join(",")')"
_test_eq "--days 7 window" "5" "$(_lib "$P" '_insights_json "$PWD" 7' | jq '.summary.deploys')"
J1=$(_lib "$P" 'printf "{\"ts\":\"%s\",\"service\":\"hc\",\"action\":\"deploy\",\"status\":\"unhealthy\",\"commit\":\"\",\"health\":\"unhealthy\",\"duration\":9}\n" "$(date "+%Y-%m-%d %H:%M:%S")" >> .muster/logs/deploy-events.log; _insights_json "$PWD" 30 hc')
_test_eq "unhealthy deploy counts as a failure in the health phase" "1|0|health" \
  "$(printf '%s' "$J1" | jq -r '.services[0] | "\(.failed)|\(.ok)|\(.failed_phases[0].phase)"')"
J0=$(_lib "$P" ': > .muster/logs/deploy-events.log; _insights_json "$PWD" 30')
_test_eq "empty log → zero deploys" "0" "$(printf '%s' "$J0" | jq '.summary.deploys')"

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  Rendering: sparklines and stacked bars"
# ═══════════════════════════════════════════════════════════════
_r() {
  (MUSTER_ROOT="$MUSTER_ROOT" LC_ALL="$1" LC_CTYPE="$1" LANG="$1" MUSTER_MINIMAL=false bash -c '
    source "$MUSTER_ROOT/lib/core/colors.sh"; source "$MUSTER_ROOT/lib/core/logger.sh"; source "$MUSTER_ROOT/lib/core/utils.sh"
    source "$MUSTER_ROOT/lib/commands/insights.sh"
    _insights_detect_utf8; _insights_glyphs; eval "$1"' _ "$2")
}
_test_eq "UTF-8 sparkline" "▁▂▃▄▅▆▇█" "$(_r en_US.UTF-8 '_ins_spark 1 2 3 4 5 6 7 8')"
_test_eq "ASCII sparkline" "_.-:=+*#" "$(_r C '_ins_spark 1 2 3 4 5 6 7 8')"
_test_eq "flat sparkline is mid-level" "::::" "$(_r C '_ins_spark 5 5 5 5')"
_test_eq "MUSTER_ASCII=1 forces ASCII" "_#" "$(MUSTER_ASCII=1 _r en_US.UTF-8 '_ins_spark 1 9')"
_test_eq "stacked bar splits by share" "##########==========" "$(_r C '_ins_bar 20 "build=10 deploy=10" plain')"
_test_eq "bar is exactly WIDTH" "40" "$(_r C '_ins_bar 40 "git_pull=3 build=97 deploy=11 health=7" plain' | awk '{ print length($0) }')"
_test_eq "small phase still visible" "-" "$(_r C '_ins_bar 20 "git_pull=1 build=200" plain' | tr -d '#')"
_test_eq "phase order: preflight git build wait deploy rollout health" ".-#>=~+" \
  "$(_r C '_ins_bar 7 "health=1 rollout=1 deploy=1 rollout_wait=1 build=1 git_pull=1 preflight=1" plain')"
_test_eq "no data, no bar" "" "$(_r C '_ins_bar 20 "" plain')"
_test_contains "legend wraps to width" $'\n' "$(_r C '_ins_legend "preflight git_pull build rollout_wait deploy rollout health" 40 4')"

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  Speed-up rules (fixtures)"
# ═══════════════════════════════════════════════════════════════
P=$(_new_project rules api,redis)
L="$P/.muster/logs/deploy-events.log"
printf 'FROM node:20\nWORKDIR /app\nCOPY . .\nRUN npm ci\nRUN npm run build\n' > "$P/Dockerfile"
printf '{}\n' > "$P/package.json"
printf '#!/usr/bin/env bash\ndocker build -t api -f Dockerfile .\n' > "$P/.muster/hooks/api/deploy.sh"
cache_miss='"cache":{"steps":9,"cached":1,"ratio":0.11,"context_bytes":120000000,"buildkit":true,"build_source":"log"}'
for d in 20 16 12 8 4; do
  _ok "$L" $(( d * DAY )) api 80 '{"hook":75,"build":60,"total":80}' "$cache_miss"
  _ok "$L" $(( d * DAY )) legacy 40 '{"hook":35,"build":30,"total":40}' '"cache":{"steps":6,"cached":6,"ratio":1,"buildkit":false,"build_source":"hook"}'
  _ok "$L" $(( d * DAY )) hc 40 '{"hook":18,"health":20,"total":40}'
  _ok "$L" $(( d * DAY )) gp 40 '{"git_pull":15,"hook":25,"total":40}'
  _ok "$L" $(( d * DAY )) k8s 60 '{"hook":55,"image_pull":30,"rollout_wait":20,"total":60}'
  _ok "$L" $(( d * DAY )) same 20 '' '"commit":"abc1234"'
  _ok "$L" $(( d * DAY )) redis 10 '' '"commit":"r7"'
  _ok "$L" $(( d * DAY )) fine 12 '{"hook":10,"health":2,"total":12}'
done
for d in 18 10 3; do
  _ev "$L" $(( d * DAY )) flaky deploy failed '"duration":30,"failed_phase":"hook","phases":{"hook":30,"total":30}'
  _ok "$L" $(( d * DAY - 300 )) flaky 30
  _ok "$L" $(( d * DAY )) canary 700 '{"hook":50,"rollout":640,"total":700}' \
    '"strategy":"canary","rollout_steps":[{"step":0,"weight":0,"status":"starting","seconds":40},{"step":1,"weight":20,"status":"active","seconds":300},{"step":2,"weight":50,"status":"active","seconds":300}]'
  _ok "$L" $(( (d + 30) * DAY )) slow 30
  _ok "$L" $(( d * DAY )) slow 60
done
J=$(_lib "$P" '_insights_json "$PWD" 30')
got=$(printf '%s' "$J" | jq -r '[.suggestions[] | "\(.id):\(.service)"] | sort | join(" ")')
for want in docker_cache_miss:api build_context:api no_buildkit:legacy unchanged_rebuild:same infra_redeploy:redis \
  slow_health:hc slow_git_pull:gp image_pull_slow:k8s repeated_failures:flaky canary_long_pauses:canary slower_trend:slow; do
  _test_contains "rule ${want%%:*} fires for ${want#*:}" " ${want} " " ${got} "
done
_test_not_contains "a fast healthy service gets no suggestion" ":fine" "$got"
_test_not_contains "infra is not flagged as unchanged_rebuild" "unchanged_rebuild:redis" "$got"
_test_eq "suggestions ranked by monthly savings" "true" \
  "$(printf '%s' "$J" | jq '[.suggestions[].savings_per_month_seconds] | . == (sort | reverse)')"
_test_contains "cache-miss names the Dockerfile problem" "copies all source before installing" \
  "$(printf '%s' "$J" | jq -r '.suggestions[] | select(.id == "docker_cache_miss") | .title')"
_test_contains "cache-miss evidence has the numbers" "11%" "$(printf '%s' "$J" | jq -r '.suggestions[] | select(.id == "docker_cache_miss") | .why')"
_test_contains "cache-miss snippet installs before COPY . ." "RUN npm ci" "$(printf '%s' "$J" | jq -r '.suggestions[] | select(.id == "docker_cache_miss") | .fix.snippet')"
_test_eq "build_context is auto-fixable" "dockerignore" "$(printf '%s' "$J" | jq -r '.suggestions[] | select(.id == "build_context") | .auto_fix')"
_test_eq "repeated_failures points to explain" "muster explain flaky" "$(printf '%s' "$J" | jq -r '.suggestions[] | select(.id == "repeated_failures") | .fix.command')"
_test_contains "slower_trend names the change" "30s to 1m00s" "$(printf '%s' "$J" | jq -r '.suggestions[] | select(.id == "slower_trend") | .why')"
_test "every suggestion has why + savings + fix" bash -c 'printf "%s" "$1" | jq -e "all(.suggestions[]; (.why | length > 0) and (.savings_per_deploy_seconds | type == \"number\") and (.fix.label | length > 0))" >/dev/null' _ "$J"

echo ""
echo "  Rules table ↔ docs"
ids=$(_lib "$P" '_insights_list_rules' | cut -d'|' -f1)
for id in $ids; do
  _test "docs/insights.md has a section for ${id}" grep -q "^### ${id}\$" "$MUSTER_ROOT/docs/insights.md"
done
emitted=$(printf '%s' "$J" | jq -r '[.suggestions[].id] | unique | .[]')
for id in $emitted; do
  _test "emitted rule ${id} is in the table" bash -c '[[ " $(echo $1) " == *" $2 "* ]]' _ "$ids" "$id"
done

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  Report: 80 columns, NO_COLOR, UTF-8/ASCII, --minimal"
# ═══════════════════════════════════════════════════════════════
_maxw() {  # widest visible line (ANSI stripped; chars, not bytes)
  local max=0 l
  local LC_ALL=en_US.UTF-8
  while IFS= read -r l; do
    l=$(printf '%s' "$l" | sed "s/$(printf '\033')\[[0-9;]*m//g")
    (( ${#l} > max )) && max=${#l}
  done
  echo "$max"
}
out=$(cd "$P" && COLUMNS=80 LC_ALL=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8 "$M" insights 2>&1)
_test_contains "header" "Deploy insights" "$out"
_test_contains "summary card (UTF-8 box)" "╭" "$out"
_test_contains "waiting time sentence" "waiting on deploys in the last 30 days" "$out"
_test_contains "sparkline glyphs" "▄" "$out"
_test_contains "speed-ups section" "Speed-ups" "$out"
_test_contains "points at --fix" "muster insights --fix" "$out"
_test "UTF-8 report fits 80 columns" bash -c '(( $1 <= 80 ))' _ "$(printf '%s\n' "$out" | _maxw)"
_test_not_contains "NO_COLOR: no escape codes" $'\033[' "$out"
out=$(cd "$P" && COLUMNS=80 LC_ALL=C LC_CTYPE=C LANG=C "$M" insights --all 2>&1)
_test_not_contains "ASCII report has no box drawing" "╭" "$out"
_test_not_contains "ASCII report has no block glyphs" "▄" "$out"
_test "ASCII report fits 80 columns" bash -c '(( $1 <= 80 ))' _ "$(printf '%s\n' "$out" | _maxw)"
out=$(cd "$P" && COLUMNS=80 LC_ALL=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8 FORCE_COLOR=1 NO_COLOR= "$M" insights 2>&1)
_test_contains "colour when forced" $'\033[' "$out"
_test "coloured report fits 80 columns" bash -c '(( $1 <= 80 ))' _ "$(printf '%s\n' "$out" | _maxw)"
out=$(cd "$P" && COLUMNS=60 LC_ALL=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8 "$M" insights 2>&1)
_test "narrow terminal (60) fits" bash -c '(( $1 <= 60 ))' _ "$(printf '%s\n' "$out" | grep -v '^       ' | _maxw)"
out=$(cd "$P" && "$M" --minimal insights 2>&1)
_test_contains "--minimal summary line" "deploys: " "$out"
_test_contains "--minimal service line" "service api: deploys=5" "$out"
_test_contains "--minimal suggestion line" "suggestion 1: [" "$out"
_test "--minimal is ASCII" bash -c '! printf "%s" "$1" | LC_ALL=C grep -q "[^ -~]"' _ "$out"
out=$(cd "$P" && "$M" insights nope 2>&1) && rc=0 || rc=$?
_test_eq "unknown service exits 1" "1" "$rc"
E=$(_new_project empty api)
out=$(cd "$E" && "$M" insights 2>&1) || true
_test_contains "empty state" "No deploys in the last 30 days" "$out"
out=$(cd "$P" && "$M" insights --rules 2>&1)
_test_contains "--rules lists the table" "docker_cache_miss" "$out"

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  --json shape"
# ═══════════════════════════════════════════════════════════════
_token "$P"
J=$(cd "$P" && MUSTER_TOKEN="$T" "$M" insights --json 2>/dev/null)
_test "valid JSON document" bash -c 'printf "%s" "$1" | jq -e "type == \"object\"" >/dev/null' _ "$J"
_test_eq "top-level keys" "days,generated_at,project,service_filter,services,suggestions,summary,window" \
  "$(printf '%s' "$J" | jq -r 'keys | join(",")')"
_test_eq "summary keys" "deploys,failed,fastest,median_seconds,ok,previous,rollbacks,slowest,success_rate,timed,total_seconds,weekly" \
  "$(printf '%s' "$J" | jq -r '.summary | keys | join(",")')"
_test "service objects carry stats" bash -c 'printf "%s" "$1" | jq -e "all(.services[]; has(\"median_seconds\") and has(\"p95_seconds\") and has(\"trend_pct\") and has(\"durations\") and has(\"phases\") and has(\"mttr_seconds\") and has(\"rollback_rate\") and has(\"per_week\") and has(\"cache\"))" >/dev/null' _ "$J"
_test_eq "suggestion keys" "auto_fix,fix,id,savings_per_deploy_seconds,savings_per_month_seconds,service,title,why" \
  "$(printf '%s' "$J" | jq -r '.suggestions[0] | keys | join(",")')"
_test_eq "--json without a token is refused" "1" "$(cd "$P" && MUSTER_TOKEN= "$M" insights --json >/dev/null 2>&1; echo $?)"

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  --fix (.dockerignore) with confirmation"
# ═══════════════════════════════════════════════════════════════
F=$(_new_project fixp api)
printf 'FROM node:20\nCOPY . .\n' > "$F/Dockerfile"
printf '{}\n' > "$F/package.json"
printf '#!/usr/bin/env bash\ndocker build -t api .\n' > "$F/.muster/hooks/api/deploy.sh"
for d in 3 2 1; do _ok "$F/.muster/logs/deploy-events.log" $(( d * DAY )) api 30 '{"hook":28,"build":20,"total":30}'; done
out=$(cd "$F" && "$M" insights --fix < /dev/null 2>&1)
_test_contains "lists the change" "add to .dockerignore: *.log .git .muster node_modules" "$out"
_test_contains "no terminal: not applied" "muster insights --fix --yes" "$out"
_test "no terminal: nothing written" test ! -f "$F/.dockerignore"
if command -v python3 >/dev/null 2>&1; then
  python3 "$SCRIPT_DIR/pty_drive.py" "$F" 20 "Apply? [y/N]=>n\n" -- "$M" insights --fix >/dev/null 2>&1 || true
  _test "answering n leaves .dockerignore alone" test ! -f "$F/.dockerignore"
  python3 "$SCRIPT_DIR/pty_drive.py" "$F" 20 "Apply? [y/N]=>y\n" -- "$M" insights --fix >/dev/null 2>&1 || true
  _test "answering y writes .dockerignore" grep -qx "node_modules" "$F/.dockerignore"
  rm -f "$F/.dockerignore"
fi
out=$(cd "$F" && "$M" insights --fix --yes < /dev/null 2>&1)
_test_contains "--yes applies" "Added 4 entries to .dockerignore" "$out"
_test "*.log stays literal (no globbing)" grep -qxF '*.log' "$F/.dockerignore"
_test "header comment" grep -q "added by muster insights --fix" "$F/.dockerignore"
out=$(cd "$F" && "$M" insights --fix --yes < /dev/null 2>&1)
_test_contains "second run: nothing to fix" "Nothing to fix automatically" "$out"
_test_eq "entries not duplicated" "1" "$(grep -cx '.git' "$F/.dockerignore")"

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  Phase timing recorded by a deploy (mocked hooks)"
# ═══════════════════════════════════════════════════════════════
D=$(_new_project dep api,web)
cat > "$D/.muster/hooks/api/deploy.sh" <<'EOF'
#!/usr/bin/env bash
echo "#1 [internal] load build definition"
echo "#3 [internal] load build context"
echo "#3 transferring context: 2.5MB done"
echo "#5 [1/3] FROM node:20"
echo "#5 CACHED"
echo "#6 [2/3] RUN npm ci"
echo "#6 DONE 1.4s"
echo "#7 [3/3] COPY . ."
echo "#7 DONE 0.2s"
sleep 1
echo "api deployed"
EOF
printf '#!/usr/bin/env bash\nsleep 1\nexit 0\n' > "$D/.muster/hooks/api/health.sh"
printf '#!/usr/bin/env bash\necho "web deployed"\nexit 3\n' > "$D/.muster/hooks/web/deploy.sh"
chmod +x "$D"/.muster/hooks/*/*.sh
jq '.services.api.health = {"type":"command","enabled":true} | .services.web.health.enabled = false' "$D/muster.json" > "$D/m.tmp" && mv "$D/m.tmp" "$D/muster.json"
(cd "$D" && "$M" hooks approve --yes >/dev/null 2>&1) || true
_token "$D"
S=$(cd "$D" && MUSTER_TOKEN="$T" "$M" deploy --json 2>/dev/null | jq -c 'select(.event == "summary")') || true
_test "summary has per-service phases" bash -c 'printf "%s" "$1" | jq -e ".services[0].phases.hook >= 1" >/dev/null' _ "$S"
EV=$(grep '"service":"api"' "$D/.muster/logs/deploy-events.log" | tail -1) || true
_test_contains "event has run_id" '"run_id":' "$EV"
_test "event phases.hook >= 1" bash -c 'printf "%s" "$1" | jq -e ".phases.hook >= 1" >/dev/null' _ "$EV"
_test "event phases.health >= 1 (health timed)" bash -c 'printf "%s" "$1" | jq -e ".phases.health >= 1" >/dev/null' _ "$EV"
_test_eq "event health status" "healthy" "$(printf '%s' "$EV" | jq -r '.health')"
_test_eq "cache steps from BuildKit output" "3" "$(printf '%s' "$EV" | jq '.cache.steps')"
_test_eq "cache hits" "1" "$(printf '%s' "$EV" | jq '.cache.cached')"
_test_eq "build context bytes" "2500000" "$(printf '%s' "$EV" | jq '.cache.context_bytes')"
_test_eq "preflight on the first service" "true" "$(printf '%s' "$EV" | jq '.phases | has("preflight")')"
_test_eq "exit code 0" "0" "$(printf '%s' "$EV" | jq '.exit_code')"
WEV=$(grep '"service":"web"' "$D/.muster/logs/deploy-events.log" | tail -1) || true
_test_eq "failed event: exit code" "3" "$(printf '%s' "$WEV" | jq '.exit_code')"
_test_eq "failed event: failed_phase" "hook" "$(printf '%s' "$WEV" | jq -r '.failed_phase')"
_test_eq "preflight only once per run" "false" "$(printf '%s' "$WEV" | jq '.phases | has("preflight")')"
_test_eq "same run_id across services" "$(printf '%s' "$EV" | jq -r .run_id)" "$(printf '%s' "$WEV" | jq -r .run_id)"
H=$(cd "$D" && MUSTER_TOKEN="$T" "$M" history --json 2>/dev/null) || true
_test "history --json gains phases + cache" bash -c 'printf "%s" "$1" | jq -e "[.[] | select(.service == \"api\")] | last | (.phases.hook >= 1) and (.cache.steps == 3) and (.duration >= 1)" >/dev/null' _ "$H"
printf '{"ts":"2026-01-01 10:00:00","service":"api","action":"deploy","status":"ok","commit":""}\n' > "$TMP/old.log"
cp "$D/.muster/logs/deploy-events.log" "$TMP/keep.log"
cp "$TMP/old.log" "$D/.muster/logs/deploy-events.log"
H=$(cd "$D" && MUSTER_TOKEN="$T" "$M" history --json 2>/dev/null) || true
_test_eq "old events: phases null" "null" "$(printf '%s' "$H" | jq '.[0].phases')"
cp "$TMP/keep.log" "$D/.muster/logs/deploy-events.log"
out=$(cd "$D" && "$M" deploy api 2>&1 < /dev/null) || true
_test_contains "non-JSON deploy records timing too" '"phases":' "$(tail -1 "$D/.muster/logs/deploy-events.log")"

echo ""
echo "  Log scan (legacy builder, pulls, pod wait)"
cat > "$TMP/legacy.log" <<'EOF'
Sending build context to Docker daemon  64.5MB
Step 1/4 : FROM node:20
 ---> Using cache
Step 2/4 : COPY . .
Step 3/4 : RUN npm ci
Step 4/4 : CMD ["node"]
Successfully pulled image "registry/app:1" in 12.4s (12.4s including waiting)
2/3 pods ready (15s)
3/3 pods ready (25s)
EOF
out=$(_lib "$TMP" '_PERF_HOOK_S=50; _perf_scan_log "'"$TMP"'/legacy.log"; echo "$_PERF_C_STEPS $_PERF_C_CACHED $_PERF_C_CTX $_PERF_C_BUILDKIT $_PERF_BUILD_S $_PERF_C_SRC $_PERF_PULL_S $_PERF_RWAIT_S"')
_test_eq "legacy: steps cached ctx buildkit build(=hook) source pull wait" "4 1 64500000 false 50 hook 12 25" "$out"

echo ""
echo "  Slow-deploy notice"
N="$TMP/notice"; mkdir -p "$N/.muster/logs"; : > "$N/.muster/logs/deploy-events.log"
for i in 1 2 3 4 5 6; do _ok "$N/.muster/logs/deploy-events.log" $(( i * 3600 )) web 100; done
_ok "$N/.muster/logs/deploy-events.log" 10 web 192   # the deploy that just ran
out=$(_lib "$N" 'DIM=""; RESET=""; _perf_slow_notice "$PWD" web Web 192')
_test_eq "much slower → one line" "  Web took 3m12s (median 1m40s) — muster insights web" "$out"
out=$(_lib "$N" '_perf_slow_notice "$PWD" web Web 110')
_test_eq "about usual → nothing" "" "$out"

# ═══════════════════════════════════════════════════════════════
echo ""
echo "  Next step + doctor"
# ═══════════════════════════════════════════════════════════════
X=$(_new_project nexts web)
XL="$X/.muster/logs/deploy-events.log"
for d in 13 11 9; do _ok "$XL" $(( d * DAY )) web 100; done
for d in 5 3 1; do _ok "$XL" $(( d * DAY )) web 140; done
ns=$(_lib "$X" 'source "$MUSTER_ROOT/lib/core/nextstep.sh"; _next_step "$PWD"; echo "$NEXT_STEP_KIND|$NEXT_STEP_ACTION|$NEXT_STEP_SERVICE|$NEXT_STEP_TEXT"')
_test_eq "Next step kind/action/service" "perf|Insights|web" "$(printf '%s' "$ns" | cut -d'|' -f1-3)"
_test_contains "Next step text" "Deploys of web got 40% slower this week — see muster insights web" "$ns"
_test "alert cached" test -f "$X/.muster/logs/.insights_alert"
: > "$XL"; for d in 13 11 9 5 3 1; do _ok "$XL" $(( d * DAY )) web 100; done
ns=$(_lib "$X" 'source "$MUSTER_ROOT/lib/core/nextstep.sh"; _next_step "$PWD"; echo "$NEXT_STEP_KIND"')
_test_eq "steady deploys: no perf step" "ok" "$ns"
DJ=$(cd "$P" && MUSTER_TOKEN="$T" "$M" doctor --json 2>/dev/null) || true
_test_contains "doctor has a Performance category" '"category":"Performance"' "$DJ"
_test_contains "doctor names the top speed-up" "Speed-up: " "$DJ"

echo ""
printf '  %d/%d tests passed\n' "$PASS" "$TOTAL"
[[ "$FAIL" -eq 0 ]]
