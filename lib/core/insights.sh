#!/usr/bin/env bash
# muster/lib/core/insights.sh — Deploy analytics + offline speed-up rules
#
# Reads the phase timing that deploys record in .muster/logs/deploy-events.log
# (lib/core/perf.sh) plus a few facts about the project (Dockerfiles,
# .dockerignore, muster.json) and produces one JSON document: a summary,
# per-service stats (median, p95, trend, sparkline data, phase breakdown,
# MTTR, rollback rate, frequency) and ranked speed-up suggestions.
#
# Deterministic and offline, like lib/core/hints.sh. The rule table below
# (_ir id title) lists every suggestion; the logic for each lives in the jq
# program (_INSIGHTS_JQ), keyed by the same id. docs/insights.md has a
# section per rule (tests/test_insights.sh checks that).
#
# Public API:
#   _insights_json DIR [DAYS] [SERVICE] [--no-facts]   print the document
#   _insights_facts DIR                                project facts as JSON
#   _insights_trend_alert DIR    sets INSIGHTS_ALERT_{SVC,PCT,CUR,PREV} when a
#                                service got >= 30% slower this week (cached)
#   _insights_fix_dockerignore DIR ENTRY...            append .dockerignore lines
#   _insights_list_rules                               id|title (docs, --rules)

_IR_ID=()
_IR_TITLE=()
_ir() {
  local i=${#_IR_ID[@]}
  _IR_ID[$i]="$1"
  _IR_TITLE[$i]="$2"
}

# ── Rule table (evaluation: _INSIGHTS_JQ, ranked by estimated time saved) ──
_ir docker_cache_miss    "Docker layer cache misses (dependency install re-runs every build)"
_ir build_context        "Large Docker build context or missing .dockerignore entries"
_ir no_buildkit          "Builds use the legacy Docker builder instead of BuildKit"
_ir unchanged_rebuild    "Services redeployed with no code change"
_ir infra_redeploy       "Infrastructure services redeployed on every run"
_ir slow_health          "Health checks take a large share of the deploy"
_ir slow_git_pull        "git pull before the deploy is slow"
_ir image_pull_slow      "Kubernetes rollout waits dominated by image pulls"
_ir repeated_failures    "Repeated failures in the same phase"
_ir canary_long_pauses   "Canary bake pauses longer than they need to be"
_ir slower_trend         "Deploys got slower than the previous period"

_insights_list_rules() {
  local i=0
  while (( i < ${#_IR_ID[@]} )); do
    printf '%s|%s\n' "${_IR_ID[$i]}" "${_IR_TITLE[$i]}"
    i=$(( i + 1 ))
  done
}

# Dockerfile analysis: prints "copy_line install_line kind" (0 when absent)
_insights_dockerfile_scan() {
  local df="$1"
  [[ -f "$df" ]] || { printf '0 0 -'; return 0; }
  awk '
    { l = tolower($0) }
    l ~ /^[ \t]*(copy|add)[ \t]+(--[^ \t]+[ \t]+)*\.\/?[ \t]+/ && !copy_all { copy_all = NR }
    !inst && l ~ /^[ \t]*run[ \t]/ {
      k = ""
      if (l ~ /pnpm (i|install)/) k = "pnpm"
      else if (l ~ /yarn( install|$| --)/) k = "yarn"
      else if (l ~ /npm (ci|install|i( |$))/) k = "npm"
      else if (l ~ /poetry install/) k = "poetry"
      else if (l ~ /pip3? install/) k = "pip"
      else if (l ~ /go mod download/) k = "go"
      else if (l ~ /bundle install/) k = "bundle"
      else if (l ~ /cargo (build|fetch)/) k = "cargo"
      else if (l ~ /composer install/) k = "composer"
      if (k != "") { inst = NR; kind = k }
    }
    END { printf "%d %d %s", copy_all + 0, inst + 0, (kind == "" ? "-" : kind) }' "$df" 2>/dev/null || printf '0 0 -'
}

# Dockerfile a service builds with (from its deploy hook), "" when none
_insights_dockerfile_for() {
  local dir="$1" svc="$2" hook df=""
  hook="${dir}/.muster/hooks/${svc}/deploy.sh"
  [[ -f "$hook" ]] || return 0
  grep -qE 'docker (build|buildx build|compose build)|docker-compose build' "$hook" 2>/dev/null || return 0
  df=$(grep -E 'docker (buildx )?build' "$hook" 2>/dev/null | grep -oE -- "-f[ =]+[\"']?[^\"' ]+" | head -1 \
    | sed -E "s/^-f[ =]+[\"']?//")
  if [[ -z "$df" ]]; then
    if [[ -f "${dir}/${svc}/Dockerfile" ]]; then df="${svc}/Dockerfile"
    else df="Dockerfile"
    fi
  fi
  case "$df" in
    *'$'*|*'{{'*) df="Dockerfile" ;;
  esac
  [[ "$df" == /* ]] || df="${dir}/${df}"
  printf '%s' "$df"
}

# Project facts the rules need (no secrets: config shape + file checks)
_insights_facts() {
  local dir="$1" svc services
  command -v jq >/dev/null 2>&1 || { printf '{}'; return 0; }
  services=$(config_services 2>/dev/null)

  # .dockerignore: entries worth having that are missing
  local di="${dir}/.dockerignore" want=() w missing=() have_di=false
  [[ -f "$di" ]] && have_di=true
  want[${#want[@]}]=".git"
  want[${#want[@]}]=".muster"
  if [[ -f "${dir}/package.json" ]] || ls "${dir}"/*/package.json >/dev/null 2>&1; then
    want[${#want[@]}]="node_modules"
  fi
  if [[ -f "${dir}/requirements.txt" || -f "${dir}/pyproject.toml" ]]; then
    want[${#want[@]}]="__pycache__"
    [[ -d "${dir}/.venv" ]] && want[${#want[@]}]=".venv"
  fi
  want[${#want[@]}]="*.log"
  # Another service's directory inside a build context (build_context.sh)
  local overlaps="[]"
  if declare -F _build_context_detect >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/build_context.sh" 2>/dev/null; then
    _build_context_detect >/dev/null 2>&1 || true
    local _iss _p _c _x _d
    for _iss in ${_BUILD_CONTEXT_ISSUES[@]+"${_BUILD_CONTEXT_ISSUES[@]}"}; do
      IFS='|' read -r _p _c _x _d <<<"$_iss"
      [[ "$_d" =~ ^[A-Za-z0-9._/-]+$ ]] || continue
      overlaps=$(printf '%s' "$overlaps" | jq -c --arg p "$_p" --arg c "$_c" --arg x "$_x" --arg d "$_d" \
        '. + [{parent: $p, child: $c, context: $x, dir: $d}]')
      want[${#want[@]}]="$_d"
    done
  fi
  for w in "${want[@]}"; do
    if [[ "$have_di" == "true" ]] && grep -qxF -e "$w" -e "${w}/" -e "/${w}" -e "**/${w}" "$di" 2>/dev/null; then
      continue
    fi
    missing[${#missing[@]}]="$w"
  done
  local miss_json="[]"
  (( ${#missing[@]} > 0 )) && miss_json=$(printf '%s\n' "${missing[@]}" | jq -R . | jq -sc 'unique')

  local svcs_json="{}"
  while IFS= read -r svc; do
    [[ -z "$svc" ]] && continue
    local df scan cl il kind infra=false strat steps htimeout gp remote ctxdir=""
    df=$(_insights_dockerfile_for "$dir" "$svc")
    scan=$(_insights_dockerfile_scan "$df")
    read -r cl il kind <<<"$scan"
    if declare -F _is_infra_service >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/templates.sh" 2>/dev/null; then
      _is_infra_service "$svc" 2>/dev/null && infra=true
    fi
    local cfg
    cfg=$(jq -r --arg s "$svc" '.services[$s] // {} | [
        ((.strategy // "rolling") | if type == "object" then (.type // "rolling") else . end),
        ((.strategy | if type == "object" then (.steps // []) else [] end) | tojson),
        ((.health.timeout // "") | tostring), (.git_pull.branch // ""), ((.remote.enabled // false) | tostring)]
      | join("\u001f")' "$CONFIG_FILE" 2>/dev/null)
    IFS=$'\x1f' read -r strat steps htimeout gp remote <<<"$cfg"
    [[ -z "$strat" ]] && strat="rolling"
    printf '%s' "$steps" | jq -e 'type == "array"' >/dev/null 2>&1 || steps="[]"
    [[ "$htimeout" =~ ^[0-9]+$ ]] || htimeout=""
    [[ "$remote" == "true" ]] || remote=false
    [[ -d "${dir}/${svc}" ]] && ctxdir="$svc"
    local rel_df=""
    [[ -n "$df" ]] && rel_df="${df#"${dir}"/}"
    svcs_json=$(printf '%s' "$svcs_json" | jq -c --arg s "$svc" --arg df "$rel_df" --argjson cl "${cl:-0}" \
      --argjson il "${il:-0}" --arg kind "$kind" --argjson infra "$infra" --arg strat "$strat" \
      --argjson steps "$steps" --arg ht "$htimeout" --arg gp "$gp" --argjson remote "$remote" --arg dir "$ctxdir" '
      .[$s] = {dockerfile: (if $df == "" then null else {path: $df, copy_line: $cl, install_line: $il,
                 install: (if $kind == "-" then null else $kind end),
                 copy_before_install: ($cl > 0 and $il > 0 and $cl < $il)} end),
               infra: $infra, strategy: $strat, canary_steps: $steps,
               health_timeout: (if $ht == "" then null else ($ht | tonumber) end),
               git_pull_branch: (if $gp == "" then null else $gp end), remote: $remote,
               dir: (if $dir == "" then null else $dir end)}' 2>/dev/null) || true
  done <<< "$services"

  jq -nc --argjson s "$svcs_json" --argjson m "$miss_json" --argjson o "$overlaps" --argjson e "$have_di" \
    '{services: $s, dockerignore: {exists: $e, missing: $m}, overlaps: $o}'
}

# The analytics + rules program. Inputs: $ev (events), $facts, $now
# ("YYYY-MM-DD HH:MM:SS" local), $days, $svc ("" = all), $project.
# Keep this free of single quotes (it is a single-quoted bash string).
_INSIGHTS_JQ='
def r: if . == null then null else (. + 0.5 | floor) end;
def epoch: (try (strptime("%Y-%m-%d %H:%M:%S") | mktime) catch null);
def med: (sort) as $s | ($s | length) as $n
  | if $n == 0 then null elif $n % 2 == 1 then $s[($n - 1) / 2 | floor]
    else (($s[$n / 2 - 1] + $s[$n / 2]) / 2) end;
def p95: (sort) as $s | ($s | length) as $n
  | if $n == 0 then null else $s[([((($n * 0.95) | ceil) - 1), 0] | max)] end;
def avg: if length == 0 then null else (add / length) end;
def fmt: (. | r) as $s
  | if $s == null then "?"
    elif $s >= 172800 then "\($s / 86400 | floor)d \((($s % 86400) / 3600 | floor))h"
    elif $s >= 3600 then "\($s / 3600 | floor)h \((($s % 3600) / 60 | floor) | tostring | if length < 2 then "0" + . else . end)m"
    elif $s >= 60 then "\($s / 60 | floor)m\(($s % 60) | tostring | if length < 2 then "0" + . else . end)s"
    else "\($s)s" end;
def pct: ((. * 100) | r | tostring) + "%";
def mb: ((. / 1000000) | r | tostring) + " MB";
def segs: . as $p | ($p.hook // 0) as $h | ($p.build // 0) as $b | ($p.rollout_wait // 0) as $w
  | {preflight: ($p.preflight // 0), git_pull: ($p.git_pull // 0), build: $b, rollout_wait: $w,
     deploy: ([$h - $b - $w, 0] | max), rollout: ($p.rollout // 0), health: ($p.health // 0)};
def segkeys: ["preflight", "git_pull", "build", "rollout_wait", "deploy", "rollout", "health"];
def segavg: . as $sg | if ($sg | length) == 0 then null
  else (segkeys | map({key: ., value: ([$sg[][.]] | avg)}) | from_entries) end;
def mark_snapshots: . as $l
  | [range(0; $l | length) as $i | $l[$i] as $x | ($l[$i + 1] // {}) as $nx
     | $x + {snap: ($x.snapshot == true
         or ($x.action == "rollback" and (($x.strategy // "") | test("^(blue-green|canary)$"))
             and $nx.action == "deploy" and ($nx.strategy // "") == $x.strategy))}];
def recovered: (.action == "deploy" and .status == "ok")
  or (.action == "rollback" and .status == "ok" and (.snap | not))
  or ((.action == "promote" or .action == "abort") and .status == "ok");
def changekey: if ((.commit // "") != "") then .commit
  elif ((.version // "") != "" and ((.version | startswith("rev-")) | not)) then .version else null end;

def stats($s; $all; $from; $pfrom; $days):
  ($all | map(select(.service == $s)) | mark_snapshots) as $sa
  | ($sa | map(select(.e >= $from))) as $c
  | ($sa | map(select(.e >= $pfrom and .e < $from))) as $p
  | ($c | map(select(.action == "deploy" and (.status == "ok" or .status == "failed")))) as $d
  | ($d | map(select(.status == "ok"))) as $ok
  | ($d | map(select(.status == "failed"))) as $fail
  | ($p | map(select(.action == "deploy" and (.status == "ok" or .status == "failed")))) as $pd
  | ($ok | map(.duration | numbers)) as $durs
  | ($pd | map(select(.status == "ok") | .duration | numbers)) as $pdurs
  | ($durs | med) as $m | ($pdurs | med) as $pm
  | ($ok | map(select(.phases | type == "object") | .phases | segs)) as $sg
  | ($pd | map(select(.status == "ok" and (.phases | type == "object")) | .phases | segs)) as $psg
  | ($sg | segavg) as $ph | ($psg | segavg) as $pph
  | ($sa | map(select(.action == "deploy" and (.status == "ok" or .status == "failed")))) as $dall
  | ([range(0; $dall | length) as $i | $dall[$i] as $x
      | select($x.status == "failed" and $x.e >= $from and ($i == 0 or $dall[$i - 1].status != "failed"))
      | ($sa | map(select(.e > $x.e and recovered)) | first) as $rec
      | if $rec then ($rec.e - $x.e) else empty end]) as $rt
  | ($c | map(select((.action == "rollback" and .status == "ok" and (.snap | not)) or (.action == "abort" and .status == "ok"))) | length) as $rb
  | ($sa | map(select(.action == "deploy" and .status == "ok"))) as $okall
  | ([range(1; $okall | length) as $i | select($okall[$i].e >= $from)
      | ($okall[$i] | changekey) as $k | select($k != null and $k == ($okall[$i - 1] | changekey))] | length) as $unchanged
  | ($ok | map(select(((.cache.steps // 0) > 0))) | .[-10:]) as $cache
  | ($ok | map(select((.cache.context_bytes // 0) > 0) | .cache.context_bytes) | .[-10:]) as $ctx
  | ($ok | map(select(.strategy == "canary" and (.rollout_steps | type == "array"))
      | [.rollout_steps[] | select(.status == "active" and .step >= 1) | .seconds] | add // 0)) as $bakes
  | ($c | map(select(.strategy == "canary" and (.action == "abort" or (.action == "deploy" and .status == "failed")))) | length) as $caborts
  | (($d | length) * 30 / $days) as $permonth
  | {service: $s,
     deploys: ($d | length), ok: ($ok | length), failed: ($fail | length),
     cancelled: ($c | map(select(.action == "deploy" and .status == "cancelled")) | length),
     success_rate: (if ($d | length) > 0 then (($ok | length) / ($d | length)) else null end),
     timed: ($durs | length),
     median_seconds: ($m | r), p95_seconds: ($durs | p95 | r), mean_seconds: ($durs | avg | r),
     previous_median_seconds: ($pm | r), previous_deploys: ($pd | length),
     trend_pct: (if ($m != null and $pm != null and $pm > 0 and ($durs | length) >= 2 and ($pdurs | length) >= 2)
                 then ((($m - $pm) / $pm * 100) | r) else null end),
     durations: ($durs | .[-24:] | map(r)),
     phases: (if $ph == null then null else ($ph | map_values(r)) end),
     previous_phases: (if $pph == null then null else ($pph | map_values(r)) end),
     slowest_phase: (if $ph == null then null else
       ($ph | to_entries | max_by(.value)) as $mx
       | ([$ph[]] | add) as $tot
       | {name: $mx.key, seconds: ($mx.value | r), share: (if $tot > 0 then (($mx.value / $tot * 100) | r) / 100 else 0 end)} end),
     image_pull_seconds: ($ok | map(.phases.image_pull // empty | numbers) | avg | r),
     mttr_seconds: ($rt | avg | r), incidents: ($rt | length),
     rollbacks: $rb, rollback_rate: (if ($d | length) > 0 then (($rb / ($d | length) * 100) | r) / 100 else null end),
     per_week: (((($d | length) / ($days / 7) * 10) | r) / 10),
     per_month: $permonth,
     unchanged: $unchanged,
     cache: {samples: ($cache | length),
             ratio: ($cache | map(.cache.ratio // ((.cache.cached // 0) / .cache.steps)) | avg | if . == null then null else ((. * 100) | r) / 100 end),
             context_bytes: ($ctx | avg | r),
             legacy_builder: ($cache | map(select(.cache.buildkit == false)) | length > 0),
             build_source: ($cache | map(.cache.build_source // empty) | last)},
     failed_phases: ($fail | group_by(.failed_phase // "hook") | map({phase: (.[0].failed_phase // "hook"), count: length}) | sort_by(-.count)),
     canary: {deploys: ($bakes | length), bake_seconds: ($bakes | avg | r), aborted: $caborts},
     last_deploy: ($d | last | .ts)};

def sug($id; $x; $title; $why; $spd; $spm; $fix; $auto):
  {id: $id, service: $x.service, title: $title, why: $why,
   savings_per_deploy_seconds: ([($spd | r), 0] | max),
   savings_per_month_seconds: ([((if $spm == null then ($spd * $x.per_month) else $spm end) | r), 0] | max),
   fix: $fix, auto_fix: $auto};

def snippet($kind):
  {npm: "COPY package.json package-lock.json ./\nRUN npm ci\nCOPY . .",
   yarn: "COPY package.json yarn.lock ./\nRUN yarn install --frozen-lockfile\nCOPY . .",
   pnpm: "COPY package.json pnpm-lock.yaml ./\nRUN pnpm install --frozen-lockfile\nCOPY . .",
   pip: "COPY requirements.txt ./\nRUN pip install -r requirements.txt\nCOPY . .",
   poetry: "COPY pyproject.toml poetry.lock ./\nRUN poetry install --no-root\nCOPY . .",
   go: "COPY go.mod go.sum ./\nRUN go mod download\nCOPY . .",
   bundle: "COPY Gemfile Gemfile.lock ./\nRUN bundle install\nCOPY . .",
   cargo: "COPY Cargo.toml Cargo.lock ./\nRUN cargo fetch\nCOPY . .",
   composer: "COPY composer.json composer.lock ./\nRUN composer install\nCOPY . ."}[$kind // ""]
  // "COPY <dependency manifests> ./\nRUN <install dependencies>\nCOPY . .";

def rules($x; $f; $g):
  ($x.phases // {}) as $ph
  | ($x.median_seconds // 0) as $m
  | [
    # Docker layer cache misses
    (if $x.cache.ratio != null and $x.cache.samples >= 2 and $x.cache.ratio < 0.5 and ($ph.build // 0) >= 15 then
       ($ph.build) as $b | ($f.dockerfile // {}) as $df
       | ($b * (1 - $x.cache.ratio) * 0.6) as $save
       | if $df.copy_before_install == true then
           sug("docker_cache_miss"; $x; "\($x.service): Dockerfile copies all source before installing dependencies";
             "Only \($x.cache.ratio | pct) of build steps hit the layer cache over \($x.cache.samples) builds (avg build \($b | fmt)). \($df.path) runs COPY . (line \($df.copy_line)) before the \($df.install // "dependency") install (line \($df.install_line)), so any source change re-installs dependencies.";
             $save; null;
             {label: "Copy the dependency manifests and install before COPY . . in \($df.path)", command: null, snippet: snippet($df.install)}; null)
         else
           sug("docker_cache_miss"; $x; "\($x.service): most Docker build steps miss the layer cache";
             "Only \($x.cache.ratio | pct) of build steps hit the layer cache over \($x.cache.samples) builds (avg build \($b | fmt)).";
             $save; null;
             {label: "Order the Dockerfile from least to most often changing; install dependencies before copying source", command: null, snippet: snippet($df.install)}; null)
         end
     else empty end),

    # Build context size / .dockerignore
    (if ($f.dockerfile != null) and ((($x.cache.context_bytes // 0) >= 50000000) or ($g.dockerignore.exists == false)
         or ([$g.overlaps[]? | select(.parent == $x.service)] | length > 0)) then
       ($x.cache.context_bytes // 0) as $cb
       | ([$g.overlaps[]? | select(.parent == $x.service) | .dir]) as $ov
       | ([($cb / 40000000), 2] | max) as $save
       | sug("build_context"; $x;
           (if $cb >= 50000000 then "\($x.service): Docker build context is \($cb | mb)"
            elif $g.dockerignore.exists == false then "\($x.service): no .dockerignore, the whole directory is sent to Docker"
            else "\($x.service): build context includes other services" end);
           ([(if $cb > 0 then "Docker receives \($cb | mb) of build context per build" else null end),
             (if $g.dockerignore.exists == false then "the project has no .dockerignore" else null end),
             (if ($ov | length) > 0 then "the context also contains \($ov | join(", ")) (other services)" else null end),
             (if ($g.dockerignore.missing | length) > 0 then "not ignored: \($g.dockerignore.missing | join(" "))" else null end)]
            | map(select(. != null)) | join("; ") | (.[0:1] | ascii_upcase) + .[1:] + ".");
           $save; null;
           {label: "Add \($g.dockerignore.missing | join(" ")) to .dockerignore", command: "muster insights --fix", snippet: ($g.dockerignore.missing | join("\n"))};
           (if ($g.dockerignore.missing | length) > 0 then "dockerignore" else null end))
     else empty end),

    # Legacy builder
    (if $x.cache.legacy_builder == true and ($ph.build // 0) >= 10 then
       sug("no_buildkit"; $x; "\($x.service): builds use the legacy Docker builder";
         "The build log shows classic \"Step N/M\" output (avg build \($ph.build | fmt)). BuildKit builds stages in parallel and caches better.";
         ($ph.build * 0.25); null;
         {label: "Enable BuildKit before docker build in .muster/hooks/\($x.service)/deploy.sh", command: null, snippet: "export DOCKER_BUILDKIT=1"}; null)
     else empty end),

    # Redeploying unchanged code
    (if $x.unchanged >= 2 and $x.deploys > 0 and ($x.unchanged / $x.deploys) >= 0.2 and $m >= 5 and ($f.infra != true) then
       ($x.unchanged / $x.deploys) as $fr
       | sug("unchanged_rebuild"; $x; "\($x.service): redeployed \($x.unchanged) times with no code change";
           "\($x.unchanged) of \($x.deploys) deploys of \($x.service) shipped the same commit as the deploy before (median \($m | fmt) each).";
           ($m * $fr); null;
           {label: "Deploy only the services whose files changed", command: null,
            snippet: "git diff --quiet <last-deployed-commit> HEAD -- \($f.dir // $x.service) || muster deploy \($x.service)"}; null)
     else empty end),

    # Infra services every run
    (if $f.infra == true and $x.deploys >= 3 and $m >= 5 then
       sug("infra_redeploy"; $x; "\($x.service): infrastructure redeployed \($x.deploys) times";
         "\($x.service) is an infrastructure service but was deployed \($x.deploys) times in \($g.days) days (median \($m | fmt) each). It rarely changes.";
         ($m * 0.8); null;
         {label: "Skip it in muster deploy (deploy it explicitly when it changes: muster deploy \($x.service))", command: null,
          snippet: "\"\($x.service)\": { \"skip_deploy\": true }"}; null)
     else empty end),

    # Slow health checks
    (if ($ph.health // 0) >= 10 and $m > 0 and (($ph.health // 0) / $m) >= 0.2 then
       sug("slow_health"; $x; "\($x.service): health check takes \($ph.health | fmt) of a \($m | fmt) deploy";
         "The health check averages \($ph.health | fmt) (\((($ph.health // 0) / $m) | pct) of the deploy)\(if $f.health_timeout then ", with a \($f.health_timeout)s timeout" else "" end). Usually a slow first request or a fixed sleep in health.sh.";
         ($ph.health - 3); null;
         {label: "Lower the health timeout and make the endpoint answer before warm-up work", command: null,
          snippet: "\"\($x.service)\": { \"health\": { \"timeout\": 5 } }"}; null)
     else empty end),

    # Slow git pull
    (if ($ph.git_pull // 0) >= 8 then
       sug("slow_git_pull"; $x; "\($x.service): git pull takes \($ph.git_pull | fmt)";
         "Pulling before each deploy averages \($ph.git_pull | fmt)\(if $f.remote then " on the remote host" else "" end). Full-history fetches of a large repo are the usual cause.";
         ($ph.git_pull * 0.7); null;
         {label: "Make the clone shallow once\(if $f.remote then " (on the remote host)" else "" end); later pulls fetch only new commits",
          command: "git fetch --depth=50 origin \($f.git_pull_branch // "main")", snippet: null}; null)
     else empty end),

    # Image pulls dominate k8s rollouts
    (if (($x.image_pull_seconds // 0) >= 15) or ((($ph.rollout_wait // 0) >= 30) and $m > 0 and (($ph.rollout_wait // 0) / $m) >= 0.4) then
       ([($x.image_pull_seconds // 0), ($ph.rollout_wait // 0)] | max) as $w
       | sug("image_pull_slow"; $x; "\($x.service): pods wait \($w | fmt) for the image";
           (if ($x.image_pull_seconds // 0) >= 15 then "Kubelet image pulls average \($x.image_pull_seconds | fmt)" else "Waiting for pods averages \($ph.rollout_wait | fmt) (\((($ph.rollout_wait // 0) / $m) | pct) of the deploy)" end) + ". Smaller images start faster on every node.";
           ($w * 0.5); null;
           {label: "Use a slim base or a multi-stage build; keep imagePullPolicy IfNotPresent", command: null,
            snippet: "FROM node:20 AS build\n...\nFROM node:20-slim\nCOPY --from=build /app/dist ./dist"}; null)
     else empty end),

    # Repeated failures in one phase
    ($x.failed_phases[]? | select(.count >= 2) | . as $fp
     | sug("repeated_failures"; $x; "\($x.service): failed \($fp.count) times in the \($fp.phase | gsub("_"; " ")) phase";
         "\($fp.count) of \($x.deploys) deploys failed in \($fp.phase | gsub("_"; " "))\(if $x.mttr_seconds then "; recovering took \($x.mttr_seconds | fmt) on average" else "" end).";
         ($m * 2 * $fp.count / ([$x.deploys, 1] | max));
         ($m * 2 * $fp.count * 30 / $g.days);
         {label: "See the likely cause and a fix", command: "muster explain \($x.service)", snippet: null}; null)),

    # Canary pauses
    (if $x.canary.deploys >= 3 and $x.canary.aborted == 0 and ($x.canary.bake_seconds // 0) >= 300 then
       sug("canary_long_pauses"; $x; "\($x.service): canary bakes take \($x.canary.bake_seconds | fmt) per deploy";
         "\($x.canary.deploys) canary deploys spent \($x.canary.bake_seconds | fmt) baking on average and none were aborted in \($g.days) days.";
         ($x.canary.bake_seconds * 0.5); null;
         {label: "Halve the bake pauses in muster.json (keep the analysis gates)", command: null,
          snippet: ("\"strategy\": {\n  \"type\": \"canary\",\n  \"steps\": [\n" + (($f.canary_steps // []) | map(if (.pause | type) == "number" then .pause = ((.pause / 2) | floor) else . end) | map("    " + tojson) | join(",\n")) + "\n  ]\n}")}; null)
     else empty end),

    # Slower than the previous period
    (if ($x.trend_pct // 0) >= 25 and ($x.median_seconds - ($x.previous_median_seconds // 0)) >= 10 then
       (if $x.phases != null and $x.previous_phases != null then
          ($x.phases | to_entries | map({key, d: (.value - ($x.previous_phases[.key] // 0))}) | max_by(.d)) else null end) as $grew
       | sug("slower_trend"; $x; "\($x.service): deploys got \($x.trend_pct)% slower";
           "Median went from \($x.previous_median_seconds | fmt) to \($x.median_seconds | fmt)\(if $grew != null and $grew.d > 0 then "; \($grew.key | gsub("_"; " ")) grew the most (+\($grew.d | fmt))" else "" end).";
           ($x.median_seconds - $x.previous_median_seconds); null;
           {label: "Compare recent deploy logs for \($x.service)", command: "muster history \($x.service)", snippet: null}; null)
     else empty end)
  ];

($now | epoch) as $nowe
| ($days * 86400) as $win
| ($nowe - $win) as $from
| ($from - $win) as $pfrom
| ($facts // {}) as $facts
| ([$ev[] | select(type == "object" and (.service | type) == "string" and (.ts | type) == "string")
    | . + {e: (.ts | epoch)} | select(.e != null and .e <= $nowe + 3600)
    | (if .status == "unhealthy" then . + {status: "failed", failed_phase: "health"} else . end)
    | select((.service | startswith("fleet:")) | not)] | sort_by(.e)) as $all
| ([$all[] | select(.e >= $from and .action == "deploy") | .service] | unique
    | map(select($svc == "" or . == $svc))) as $svcs
| [$svcs[] | stats(.; $all; $from; $pfrom; $days)] as $S
| ($S | map(select(.median_seconds != null))) as $SM
| [$all[] | select(.e >= $from and .action == "deploy" and ($svc == "" or .service == $svc))] as $cd
| [$all[] | select(.e >= $pfrom and .e < $from and .action == "deploy" and ($svc == "" or .service == $svc))] as $pdd
| ($facts + {days: $days}) as $g
| {project: $project,
   generated_at: $now,
   days: $days,
   service_filter: (if $svc == "" then null else $svc end),
   window: {from: ($from | strftime("%Y-%m-%d %H:%M:%S")), to: $now},
   summary: {
     deploys: ($cd | map(select(.status == "ok" or .status == "failed")) | length),
     ok: ($cd | map(select(.status == "ok")) | length),
     failed: ($cd | map(select(.status == "failed")) | length),
     success_rate: ((($cd | map(select(.status == "ok" or .status == "failed")) | length) as $n
       | if $n > 0 then ((($cd | map(select(.status == "ok")) | length) / $n * 100) | r) / 100 else null end)),
     total_seconds: ([$cd[] | .duration | numbers] | add // 0),
     timed: ([$cd[] | .duration | numbers] | length),
     median_seconds: ([$cd[] | select(.status == "ok") | .duration | numbers] | med | r),
     previous: {deploys: ($pdd | map(select(.status == "ok" or .status == "failed")) | length),
                total_seconds: ([$pdd[] | .duration | numbers] | add // 0),
                median_seconds: ([$pdd[] | select(.status == "ok") | .duration | numbers] | med | r)},
     fastest: (if ($SM | length) > 0 then ($SM | min_by(.median_seconds) | {service, median_seconds}) else null end),
     slowest: (if ($SM | length) > 0 then ($SM | max_by(.median_seconds) | {service, median_seconds}) else null end),
     rollbacks: ([$S[].rollbacks] | add // 0),
     weekly: (([(($days / 7) | ceil), 26] | min) as $nw
       | [range(0; $nw) as $w | ($nowe - ($nw - $w) * 604800) as $a
          | {start: ($a | strftime("%Y-%m-%d")),
             deploys: ([$cd[] | select(.e >= $a and .e < $a + 604800 and (.status == "ok" or .status == "failed"))] | length),
             seconds: ([$cd[] | select(.e >= $a and .e < $a + 604800) | .duration | numbers] | add // 0)}])},
   services: $S,
   suggestions: ([$S[] | . as $x | rules($x; ($facts.services[$x.service] // {}); $g)[]]
                 | map(select(.savings_per_month_seconds > 0 or .id == "repeated_failures"))
                 | sort_by(-.savings_per_month_seconds, -.savings_per_deploy_seconds))}
'

# Print the insights document. --no-facts skips the project scan (cheap;
# file-based rules then stay quiet). Usage: _insights_json DIR [DAYS] [SVC] [--no-facts]
_insights_json() {
  local dir="$1" days="${2:-30}" svc="${3:-}" nofacts="${4:-}"
  local events="${dir}/.muster/logs/deploy-events.log" facts="{}" project now
  [[ "$days" =~ ^[0-9]+$ ]] && (( days > 0 )) || days=30
  command -v jq >/dev/null 2>&1 || return 1
  [[ "$nofacts" == "--no-facts" ]] || facts=$(_insights_facts "$dir" 2>/dev/null)
  [[ -n "$facts" ]] || facts="{}"
  project=$(config_get '.project' 2>/dev/null)
  [[ -z "$project" || "$project" == "null" ]] && project=$(basename "$dir")
  now=$(date '+%Y-%m-%d %H:%M:%S')
  # NDJSON lines only (legacy pipe/bracket formats carry no timing)
  { [[ -f "$events" ]] && grep '^{' "$events" 2>/dev/null; true; } \
    | jq -c 'select(type == "object")' 2>/dev/null \
    | jq -sc --argjson facts "$facts" --arg now "$now" --argjson days "$days" --arg svc "$svc" \
        --arg project "$project" '. as $ev | '"$_INSIGHTS_JQ"
}

# Service that got >= 30% slower this week than last (median, >= 10s more,
# >= 3 timed deploys in each week). Cached per events-log state in
# .muster/logs/.insights_alert. Sets INSIGHTS_ALERT_SVC (empty when none),
# INSIGHTS_ALERT_PCT, INSIGHTS_ALERT_CUR, INSIGHTS_ALERT_PREV.
_insights_trend_alert() {
  local dir="$1" events cache key line
  INSIGHTS_ALERT_SVC="" INSIGHTS_ALERT_PCT="" INSIGHTS_ALERT_CUR="" INSIGHTS_ALERT_PREV=""
  events="${dir}/.muster/logs/deploy-events.log"
  [[ -s "$events" ]] && command -v jq >/dev/null 2>&1 || return 1
  grep -q '"phases":' "$events" 2>/dev/null || return 1
  cache="${dir}/.muster/logs/.insights_alert"
  key="$(cksum < "$events" | tr -s ' \t' '-')$(date +%Y%m%d)"
  if [[ -f "$cache" ]]; then
    IFS='|' read -r line INSIGHTS_ALERT_SVC INSIGHTS_ALERT_PCT INSIGHTS_ALERT_CUR INSIGHTS_ALERT_PREV < "$cache"
    if [[ "$line" == "$key" ]]; then
      [[ -n "$INSIGHTS_ALERT_SVC" ]] && return 0
      return 1
    fi
    INSIGHTS_ALERT_SVC="" INSIGHTS_ALERT_PCT="" INSIGHTS_ALERT_CUR="" INSIGHTS_ALERT_PREV=""
  fi
  line=$(_insights_json "$dir" 7 "" --no-facts 2>/dev/null | jq -r '
    [.services[] | select(.trend_pct != null and .trend_pct >= 30 and .timed >= 3
       and .previous_deploys >= 3 and (.median_seconds - .previous_median_seconds) >= 10)]
    | max_by(.trend_pct) // empty
    | [.service, .trend_pct, .median_seconds, .previous_median_seconds] | map(tostring) | join("|")' 2>/dev/null)
  if [[ -n "$line" ]]; then
    IFS='|' read -r INSIGHTS_ALERT_SVC INSIGHTS_ALERT_PCT INSIGHTS_ALERT_CUR INSIGHTS_ALERT_PREV <<<"$line"
  fi
  [[ "$INSIGHTS_ALERT_SVC" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || INSIGHTS_ALERT_SVC=""
  printf '%s|%s|%s|%s|%s\n' "$key" "$INSIGHTS_ALERT_SVC" "$INSIGHTS_ALERT_PCT" "$INSIGHTS_ALERT_CUR" "$INSIGHTS_ALERT_PREV" \
    > "$cache" 2>/dev/null || true
  [[ -n "$INSIGHTS_ALERT_SVC" ]]
}

# Append entries to the project's .dockerignore (creating it), skipping
# ones already present. Entries must be plain paths/globs.
# Usage: _insights_fix_dockerignore DIR ENTRY...
_insights_fix_dockerignore() {
  local dir="$1" f e added=0
  shift
  f="${dir}/.dockerignore"
  for e in "$@"; do
    [[ "$e" =~ ^[A-Za-z0-9._*/-]+$ ]] || continue
    [[ "$e" == *..* ]] && continue
    if [[ -f "$f" ]] && grep -qxF -e "$e" -e "${e}/" "$f" 2>/dev/null; then
      continue
    fi
    if (( added == 0 )); then
      [[ -s "$f" && -n "$(tail -c1 "$f" 2>/dev/null)" ]] && printf '\n' >> "$f"
      printf '# added by muster insights --fix\n' >> "$f"
    fi
    printf '%s\n' "$e" >> "$f"
    added=$(( added + 1 ))
  done
  printf '%d' "$added"
}
