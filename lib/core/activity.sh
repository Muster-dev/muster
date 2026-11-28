#!/usr/bin/env bash
# muster/lib/core/activity.sh — Deploy activity reporting to Fleet Cloud
#
# After a deploy, rollback, restart, promote or abort (and their fleet
# variants) finishes, one small event goes to the Fleet Cloud dashboard:
#
#   POST ${MUSTER_CLOUD_API:-https://cloud.getmuster.dev}/api/activity
#
# Only when this machine is signed in (muster cloud login, or
# MUSTER_CLOUD_TOKEN in CI) and reporting isn't turned off. The event holds
# names, versions, results and timings. It never holds logs, env values,
# secrets, hook contents, IP addresses or file paths, and every string goes
# through redact_text before it leaves (fails closed: no jq, no event).
#
# Delivery is fire-and-forget: a background curl with short timeouts that
# never blocks or fails the command. Offline events wait in
# ~/.muster/activity-queue/ (0700, at most 200, oldest dropped) and go out
# after the next successful post. Guide: docs/cloud-activity.md.
#
# Call pattern (nesting-safe; only the outermost finish reports):
#   _activity_begin deploy
#   ... _history_log_event / _activity_note record what happened ...
#   _activity_finish deploy "$rc"     # returns $rc
#
# Turn off: muster settings --global cloud.activity off,
#           muster.json "cloud": {"activity": false}, or MUSTER_CLOUD_ACTIVITY=0.

ACTIVITY_SCHEMA_VERSION=1
ACTIVITY_QUEUE_MAX="${MUSTER_ACTIVITY_QUEUE_MAX:-200}"
ACTIVITY_DEFAULT_API="https://cloud.getmuster.dev"

_ACT_DEPTH=0
_ACT_CMD=""
_ACT_T0=""

_activity_queue_dir() {
  printf '%s/.muster/activity-queue' "$HOME"
}

_activity_api_base() {
  local url="${MUSTER_CLOUD_API:-}"
  if [[ -z "$url" ]] && declare -f global_config_get >/dev/null 2>&1; then
    url=$(global_config_get "cloud.api_url" 2>/dev/null)
    [[ "$url" == "null" ]] && url=""
  fi
  [[ -z "$url" ]] && url="$ACTIVITY_DEFAULT_API"
  printf '%s' "${url%/}"
}

_activity_debug() {
  [[ -n "${MUSTER_DEBUG:-}" ]] || return 0
  printf 'muster activity: %s\n' "$*" >&2
}

# ── Controls ──

# Why reporting is off ("" when it is on). Doesn't look at the token.
_activity_disabled_reason() {
  case "${MUSTER_CLOUD_ACTIVITY:-}" in
    0 | false | FALSE | off | OFF | no | NO)
      printf 'MUSTER_CLOUD_ACTIVITY=%s' "$MUSTER_CLOUD_ACTIVITY"
      return 0
      ;;
  esac
  local g=""
  if declare -f global_config_get >/dev/null 2>&1; then
    g=$(global_config_get "cloud.activity" 2>/dev/null)
  fi
  case "$g" in
    off | false)
      printf 'muster settings --global cloud.activity off'
      return 0
      ;;
  esac
  if [[ -n "${CONFIG_FILE:-}" && -f "$CONFIG_FILE" ]] && command -v jq >/dev/null 2>&1; then
    local p
    p=$(jq -r '.cloud.activity | tostring' "$CONFIG_FILE" 2>/dev/null)
    case "$p" in
      false | off)
        printf 'muster.json "cloud": {"activity": false}'
        return 0
        ;;
    esac
  fi
  return 0
}

# True when a Fleet Cloud login exists (cheap: no keychain lookup)
_activity_signed_in() {
  [[ -n "${MUSTER_CLOUD_TOKEN:-}" ]] && return 0
  declare -f global_config_get >/dev/null 2>&1 || return 1
  local ref
  ref=$(global_config_get "cloud.token_ref" 2>/dev/null)
  [[ -n "$ref" && "$ref" != "null" ]]
}

# The CLI token to report with: MUSTER_CLOUD_TOKEN (CI) or the login.
_activity_token() {
  declare -f _fleet_cloud_token_get >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/cloud.sh"
  if [[ -n "${MUSTER_CLOUD_TOKEN:-}" ]]; then
    printf '%s' "$MUSTER_CLOUD_TOKEN"
    return 0
  fi
  _activity_signed_in || return 0
  _fleet_cloud_token_get default 2>/dev/null
}

# True when an event would be sent right now.
_activity_enabled() {
  [[ -z "$(_activity_disabled_reason)" ]] || return 1
  [[ -n "$(_activity_token)" ]]
}

# Number of events waiting in the queue
_activity_queue_count() {
  local d n=0 f
  d=$(_activity_queue_dir)
  [[ -d "$d" ]] || { printf '0'; return 0; }
  for f in "$d"/*.json; do
    [[ -f "$f" ]] && n=$((n + 1))
  done
  printf '%s' "$n"
}

# ── Collecting what happened ──

_activity_run_file() {
  printf '%s/.run-%s' "$(_activity_queue_dir)" "$$"
}

_activity_ensure_dir() {
  local d
  d=$(_activity_queue_dir)
  if [[ ! -d "$d" ]]; then
    mkdir -p "$d" 2>/dev/null || return 1
  fi
  chmod 700 "$d" 2>/dev/null || true
}

# Start of a reportable command. Usage: _activity_begin action
_activity_begin() {
  _ACT_DEPTH=$((_ACT_DEPTH + 1))
  if ((_ACT_DEPTH == 1)); then
    _ACT_CMD="$1"
    _ACT_T0=$(date +%s)
    # Never signed in or switched off by env: record nothing at all
    _ACT_OFF=""
    case "${MUSTER_CLOUD_ACTIVITY:-}" in
      0 | false | FALSE | off | OFF | no | NO) _ACT_OFF=1 ;;
    esac
    [[ -z "$_ACT_OFF" ]] && ! _activity_signed_in && _ACT_OFF=1
    [[ -z "$_ACT_OFF" ]] && rm -f "$(_activity_run_file)" 2>/dev/null
  fi
  return 0
}

# One field for the run file: no tabs or newlines
_activity_field() {
  local s="$1"
  s="${s//$'\t'/ }"
  s="${s//$'\n'/ }"
  s="${s//$'\r'/ }"
  printf '%s' "$s"
}

# Record one service result. Called from _history_log_event (and fleet
# restart). Works from subshells: the run file is keyed on $$, which is
# the top-level muster process.
# Usage: _activity_note svc action status [version] [image] [strategy] [server]
#   svc "fleet:<machine>" means "the whole project on <machine>".
_activity_note() {
  ((_ACT_DEPTH > 0)) || return 0
  [[ -z "${_ACT_OFF:-}" ]] || return 0
  local svc="$1" action="$2" status="$3" version="${4:-}" image="${5:-}" strategy="${6:-}" server="${7:-}"
  if [[ "$svc" == fleet:* ]]; then
    server="${svc#fleet:}"
    svc=""
  fi
  _activity_ensure_dir || return 0
  local f
  f=$(_activity_run_file)
  (
    umask 077
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$(_activity_field "$server")" "$(_activity_field "$svc")" "$(_activity_field "$action")" \
      "$(_activity_field "$status")" "$(_activity_field "$version")" "$(_activity_field "$image")" \
      "$(_activity_field "$strategy")" >>"$f"
  ) 2>/dev/null || true
  return 0
}

# End of a reportable command; only the outermost call reports.
# Usage: _activity_finish action rc   → returns rc
_activity_finish() {
  local action="${1:-$_ACT_CMD}" rc="${2:-0}"
  if ((_ACT_DEPTH > 0)); then
    _ACT_DEPTH=$((_ACT_DEPTH - 1))
  fi
  ((_ACT_DEPTH > 0)) && return "$rc"
  _activity_finish_now "$action" "$rc"
  return "$rc"
}

# Report now regardless of nesting (exit paths: Ctrl+C → exit 130).
_activity_finish_now() {
  local action="${1:-$_ACT_CMD}" rc="${2:-0}"
  _ACT_DEPTH=0
  [[ -n "$action" ]] || return 0
  if [[ -n "${_ACT_OFF:-}" ]]; then
    _ACT_OFF=""
    _ACT_SKIP=""
    _ACT_CMD=""
    return 0
  fi
  if [[ -n "${_ACT_SKIP:-}" ]]; then
    _ACT_SKIP=""
    rm -f "$(_activity_run_file)" 2>/dev/null || true
    return 0
  fi
  # fd 4 = the real stderr, for the one-time notice; everything else is quiet
  { _activity_report "$action" "$rc"; } 4>&2 2>/dev/null || true
  rm -f "$(_activity_run_file)" 2>/dev/null || true
  _ACT_CMD=""
  return 0
}

# ── Building the event ──

_activity_uuid() {
  local u=""
  if [[ -r /proc/sys/kernel/random/uuid ]]; then
    u=$(cat /proc/sys/kernel/random/uuid 2>/dev/null)
  elif command -v uuidgen >/dev/null 2>&1; then
    u=$(uuidgen 2>/dev/null | tr 'A-F' 'a-f')
  fi
  if [[ ! "$u" =~ ^[0-9a-f-]{36}$ ]]; then
    local h
    h=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
    [[ ${#h} -eq 32 ]] || h=$(printf '%08x%08x%08x%08x' "$RANDOM$RANDOM" "$$" "$(date +%s)" "$RANDOM$RANDOM")
    u="${h:0:8}-${h:8:4}-4${h:13:3}-a${h:17:3}-${h:20:12}"
  fi
  printf '%s' "$u"
}

_activity_source() {
  case "${MUSTER_DEPLOY_SOURCE:-}" in
    mcp) printf 'mcp'; return 0 ;;
    assistant) printf 'assistant'; return 0 ;;
  esac
  if [[ -n "${MUSTER_MCP:-}" ]]; then printf 'mcp'; return 0; fi
  if [[ -n "${MUSTER_ASK:-}" ]]; then printf 'assistant'; return 0; fi
  if declare -f _ci_detected >/dev/null 2>&1 && _ci_detected; then printf 'ci'; return 0; fi
  if [[ -n "${MUSTER_CLIENT_UI:-}" ]]; then printf 'tui'; return 0; fi
  printf 'cli'
}

# "provider<TAB>run_url" for the current CI run ("" when not in CI)
_activity_ci_info() {
  declare -f _ci_detected >/dev/null 2>&1 && _ci_detected || return 0
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    local url=""
    if [[ -n "${GITHUB_REPOSITORY:-}" && -n "${GITHUB_RUN_ID:-}" ]]; then
      url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
    fi
    printf 'github\t%s' "$url"
  elif [[ -n "${GITLAB_CI:-}" ]]; then
    printf 'gitlab\t%s' "${CI_JOB_URL:-${CI_PIPELINE_URL:-}}"
  elif [[ -n "${BUILDKITE:-}" ]]; then
    printf 'buildkite\t%s' "${BUILDKITE_BUILD_URL:-}"
  elif [[ -n "${CIRCLECI:-}" ]]; then
    printf 'circleci\t%s' "${CIRCLE_BUILD_URL:-}"
  elif [[ -n "${JENKINS_URL:-}" ]]; then
    printf 'jenkins\t%s' "${BUILD_URL:-}"
  else
    printf 'other\t'
  fi
}

_activity_branch() {
  local b=""
  [[ "${GITHUB_ACTIONS:-}" == "true" ]] && b="${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-}}"
  [[ -z "$b" && -n "${CI_COMMIT_REF_NAME:-}" ]] && b="$CI_COMMIT_REF_NAME"
  if [[ -z "$b" ]]; then
    b=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || b=""
    [[ "$b" == "HEAD" ]] && b=""
  fi
  printf '%s' "$b"
}

_activity_project_name() {
  local n=""
  if [[ -n "${CONFIG_FILE:-}" && -f "$CONFIG_FILE" ]]; then
    n=$(jq -r '.project // ""' "$CONFIG_FILE" 2>/dev/null)
    [[ "$n" == "null" ]] && n=""
    [[ -z "$n" ]] && n=$(basename "$(dirname "$CONFIG_FILE")")
  fi
  printf '%s' "$n"
}

_activity_hostname() {
  local h
  h=$(hostname -s 2>/dev/null || hostname 2>/dev/null || uname -n 2>/dev/null)
  printf '%s' "${h%%.*}"
}

# Service lines (TSV: name result duration version image strategy health)
# for the local part of this run. Deploys use the per-service records of
# the deploy summary (they have durations and health); everything else
# uses the notes.
_activity_local_services() {
  local action="$1" runf="$2" seen="|"
  if [[ "$action" == "deploy" ]] && ((${#_DR_SVC[@]} > 0)); then
    local i=0
    while ((i < ${#_DR_SVC[@]})); do
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$(_activity_field "${_DR_SVC[$i]}")" "$(_activity_field "${_DR_RESULT[$i]}")" \
        "$(_activity_field "${_DR_DUR[$i]}")" "$(_activity_field "${_DR_VERSION[$i]:-}")" \
        "$(_activity_field "${_DR_IMAGE[$i]:-}")" "$(_activity_field "${_DR_STRATEGY[$i]:-}")" \
        "$(_activity_field "${_DR_HEALTH[$i]}")"
      seen="${seen}${_DR_SVC[$i]}|"
      i=$((i + 1))
    done
    # A Ctrl+C lands before the service is recorded: add it as cancelled
    [[ -f "$runf" ]] || return 0
    awk -F'\t' -v seen="$seen" '$1 == "" && $2 != "" && $4 == "cancelled" && index(seen, "|" $2 "|") == 0 {
      seen = seen $2 "|"; print $2 "\tcancelled\t\t" $5 "\t" $6 "\t" $7 "\t" }' "$runf"
    return 0
  fi
  [[ -f "$runf" ]] || return 0
  # Last note per service wins (a retry after a failure, rollout steps)
  awk -F'\t' '$1 == "" && $2 != "" { if (!($2 in last)) names[n++] = $2; last[$2] = $2 "\t" $4 "\t\t" $5 "\t" $6 "\t" $7 "\t" }
    END { for (i = 0; i < n; i++) print last[names[i]] }' "$runf"
}

# jq: build one event from the args, scrubbing every string
# shellcheck disable=SC2016
_ACT_EVENT_JQ='
def scrub: if type == "string" then
    gsub("[\u0000-\u001f\u007f]"; " ")
    | gsub("\\b(?:[0-9]{1,3}\\.){3}[0-9]{1,3}\\b"; "‹ip›")
    | gsub("\\[?\\b(?:[0-9a-fA-F]{1,4}:){4,7}[0-9a-fA-F]{1,4}\\b\\]?"; "‹ip›")
    | if test("^(?:~|/|[A-Za-z]:\\\\|\\./|\\.\\./)") then "‹path›" else . end
    | .[0:200]
  else . end;
def nn: if . == null or . == "" or . == "-" then null else scrub end;
def sres: if . == "deployed" or . == "ok" or . == "success" then "success"
  elif . == "rolled back" then "rolled_back"
  elif . == "" or . == null then "unknown"
  else . end;
($svcs | split("\n") | map(select(length > 0) | split("\t")
  | {name: (.[0] | scrub), result: (.[1] | sres),
     duration_s: ((.[2] // "") | if test("^[0-9]+$") then tonumber else null end),
     version: (.[3] | nn), image: (.[4] | nn), strategy: (.[5] | nn),
     health: ((.[6] // "") | if . == "healthy" or . == "unhealthy" or . == "disabled" then . else null end)})) as $s
| ([$s[].result]) as $r
| (if $rc == "130" or ($r | index("cancelled")) then "cancelled"
   elif $rc != "0" or ($r | index("failed")) or ($r | index("rolled_back")) then "failed"
   elif ($r | index("paused")) then "paused"
   else "success" end) as $result
| {v: ($schema | tonumber), id: $id, ts: $ts, action: $action, result: $result,
   project: ($project | nn), services: $s, duration_s: ($dur | tonumber),
   commit: ($commit | nn), branch: ($branch | nn), actor: ($actor | nn),
   source: $source, server: ($server | nn), host: ($host | nn),
   ci: (if $ci_provider == "" then null else {provider: $ci_provider, run_url: ($ci_url | if . == "" then null else .[0:300] end)} end)}
'

# Run every string value of a JSON document through redact_text. Prints
# the redacted document; fails (prints nothing) if redaction can't run.
_activity_redact_json() {
  local doc="$1" vals red n1 n2 envf=""
  declare -f redact_text >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/redact.sh" || return 1
  [[ -n "${CONFIG_FILE:-}" && -f "$(dirname "$CONFIG_FILE")/.env" ]] && envf="$(dirname "$CONFIG_FILE")/.env"
  vals=$(printf '%s' "$doc" | jq -r '. as $d | [paths(type == "string")][] as $p | $d | getpath($p)') || return 1
  n1=$(printf '%s' "$doc" | jq '[paths(type == "string")] | length') || return 1
  ((n1 == 0)) && { printf '%s' "$doc"; return 0; }
  red=$(printf '%s\n' "$vals" | redact_text "$envf") || return 1
  n2=$(printf '%s\n' "$red" | awk 'END { print NR }')
  [[ "$n1" == "$n2" ]] || return 1
  printf '%s' "$doc" | jq -c --rawfile r <(printf '%s\n' "$red") '
    ($r | rtrimstr("\n") | split("\n")) as $rv
    | [paths(type == "string")] as $ps
    | reduce range(0; $ps | length) as $i (.; setpath($ps[$i]; $rv[$i]))'
}

# Usage: _activity_build server action rc services_tsv  → event JSON
_activity_build() {
  local server="$1" action="$2" rc="$3" svcs="$4"
  local now dur commit actor ci ci_p="" ci_u=""
  now=$(date +%s)
  dur=$((now - ${_ACT_T0:-$now}))
  ((dur < 0)) && dur=0
  commit=$(git rev-parse --short HEAD 2>/dev/null) || commit=""
  actor=$(_deploy_identity 2>/dev/null) || actor=""
  ci=$(_activity_ci_info)
  if [[ -n "$ci" ]]; then
    ci_p="${ci%%$'\t'*}"
    ci_u="${ci#*$'\t'}"
  fi
  local host
  host=$(_activity_hostname)
  [[ -z "$server" ]] && server="$host"
  local ev
  ev=$(jq -nc --rawfile svcs <(printf '%s' "$svcs") \
    --arg schema "$ACTIVITY_SCHEMA_VERSION" --arg id "$(_activity_uuid)" \
    --arg ts "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg action "$action" --arg rc "$rc" \
    --arg project "$(_activity_project_name)" --arg dur "$dur" --arg commit "$commit" \
    --arg branch "$(_activity_branch)" --arg actor "$actor" --arg source "$(_activity_source)" \
    --arg server "$server" --arg host "$host" --arg ci_provider "$ci_p" --arg ci_url "$ci_u" \
    "$_ACT_EVENT_JQ") || return 1
  _activity_redact_json "$ev"
}

# Build and send the event(s) for this run. Fleet runs give one event per
# server; a local run gives one event.
_activity_report() {
  local action="$1" rc="$2" runf
  runf=$(_activity_run_file)
  case "$action" in
    deploy | rollback | restart | promote | abort) ;;
    *) return 0 ;;
  esac
  local have_local=false
  if [[ "$action" == "deploy" ]] && ((${#_DR_SVC[@]} > 0)); then
    have_local=true
  elif [[ -f "$runf" ]] && awk -F'\t' '$1 == "" && $2 != "" { f = 1 } END { exit !f }' "$runf"; then
    have_local=true
  fi
  local servers=""
  [[ -f "$runf" ]] && servers=$(awk -F'\t' '$1 != "" && !s[$1]++ { print $1 }' "$runf")
  [[ "$have_local" == "true" || -n "$servers" ]] || return 0

  command -v jq >/dev/null 2>&1 || return 0
  command -v curl >/dev/null 2>&1 || return 0
  # Load the token + client-header helpers in this shell (not in a $(...))
  declare -f _muster_client_header >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/cloud.sh"
  local why
  why=$(_activity_disabled_reason)
  if [[ -n "$why" ]]; then
    _activity_debug "off (${why})"
    return 0
  fi
  local tok
  tok=$(_activity_token)
  if [[ -z "$tok" ]]; then
    _activity_debug "not signed in to Fleet Cloud"
    return 0
  fi

  local files=() ev
  if [[ "$have_local" == "true" ]]; then
    ev=$(_activity_build "" "$action" "$rc" "$(_activity_local_services "$action" "$runf")") && [[ -n "$ev" ]] &&
      files[${#files[@]}]=$(_activity_enqueue "$ev")
  fi
  local srv svcs st
  while IFS= read -r srv; do
    [[ -n "$srv" ]] || continue
    # Per-server services (fleet restart) plus the machine-level result
    svcs=$(awk -F'\t' -v s="$srv" '$1 == s && $2 != "" { print $2 "\t" $4 "\t\t" $5 "\t" $6 "\t" $7 "\t" }' "$runf")
    st=$(awk -F'\t' -v s="$srv" '$1 == s { if ($4 == "failed") f = 1; else if ($4 == "cancelled") c = 1 } END { print (f ? "1" : (c ? "130" : "0")) }' "$runf")
    [[ "$rc" == "130" ]] && st=130
    ev=$(_activity_build "$srv" "$action" "$st" "$svcs") && [[ -n "$ev" ]] &&
      files[${#files[@]}]=$(_activity_enqueue "$ev")
  done <<<"$servers"
  ((${#files[@]} > 0)) || return 0

  _activity_notice_once
  _activity_send "$tok" "${files[@]}"
}

# ── Queue + delivery ──

# Write an event into the queue; prints its path.
_activity_enqueue() {
  local ev="$1" d f
  _activity_ensure_dir || return 1
  d=$(_activity_queue_dir)
  f="${d}/$(date +%s)-$$-${RANDOM}.json"
  (
    umask 077
    printf '%s\n' "$ev" >"$f"
  ) || return 1
  _activity_prune
  printf '%s' "$f"
}

# Keep at most ACTIVITY_QUEUE_MAX events (drop the oldest)
_activity_prune() {
  local d n drop f
  d=$(_activity_queue_dir)
  n=$(_activity_queue_count)
  ((n > ACTIVITY_QUEUE_MAX)) || return 0
  drop=$((n - ACTIVITY_QUEUE_MAX))
  for f in $(cd "$d" && ls -1tr -- *.json 2>/dev/null | head -n "$drop"); do
    rm -f "${d}/${f}"
  done
}

# Print the first-post notice once per machine (stderr, so --json stays clean)
_activity_notice_once() {
  local s="$HOME/.muster/.activity_notice_shown"
  [[ -f "$s" ]] && return 0
  printf '%b\n' "  ${DIM:-}Deploy activity is shared with your Fleet Cloud account (names, versions, results — never logs or secrets). Turn off: muster settings --global cloud.activity off${RESET:-}" >&4
  (umask 077; : >"$s") 2>/dev/null || true
}

# POST one queued file. Prints the HTTP status ("000" = no connection).
_activity_post_file() {
  local tok="$1" file="$2" code
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" |
    curl -sS -K - -o /dev/null -w '%{http_code}' \
      --connect-timeout "${MUSTER_ACTIVITY_CONNECT_TIMEOUT:-3}" --max-time "${MUSTER_ACTIVITY_MAX_TIME:-5}" \
      -H 'Content-Type: application/json' \
      -H "X-Muster-Client: $(_muster_client_header)" \
      -X POST --data-binary @"$file" "$(_activity_api_base)/api/activity" 2>/dev/null) || true
  [[ "$code" =~ ^[0-9]{3}$ ]] || code="000"
  printf '%s' "$code"
}

# What to do with a file after a POST: sent | keep | drop
_activity_disposition() {
  case "$1" in
    2??) printf 'sent' ;;
    000 | 408 | 425 | 429 | 500 | 502 | 503 | 504) printf 'keep' ;;
    *) printf 'drop' ;; # 4xx (bad token, pro_required, no endpoint yet), 501
  esac
}

# POST files in order until one can't connect. Usage: _activity_post_files tok file...
_activity_post_files() {
  local tok="$1" f code
  shift
  for f in "$@"; do
    [[ -f "$f" ]] || continue
    code=$(_activity_post_file "$tok" "$f")
    _activity_debug "POST /api/activity ${f##*/} → ${code}"
    case "$(_activity_disposition "$code")" in
      sent | drop) rm -f "$f" ;;
      keep) return 1 ;; # offline / server trouble: the rest waits for next time
    esac
  done
  return 0
}

# Deliver this run's events. With the flush lock, send the whole queue
# oldest first (this run's events included); without it (another muster is
# flushing, or _ACT_NO_FLUSH on CI) send just this run's events.
# Usage: _activity_deliver tok file...
_activity_deliver() {
  local tok="$1"
  shift
  local d lock
  d=$(_activity_queue_dir)
  lock="${d}/.flush.lock"
  if [[ -z "${_ACT_NO_FLUSH:-}" ]] && _activity_lock "$lock"; then
    local files=() f n=0
    for f in $(cd "$d" && ls -1tr -- *.json 2>/dev/null); do
      files[${#files[@]}]="${d}/${f}"
      n=$((n + 1))
      ((n >= ${MUSTER_ACTIVITY_FLUSH_MAX:-200})) && break
    done
    _activity_post_files "$tok" ${files[@]+"${files[@]}"} || true
    _activity_gc_runs
    rmdir "$lock" 2>/dev/null || true
    return 0
  fi
  _activity_post_files "$tok" "$@" || true
}

# mkdir lock; a lock older than two minutes is from a killed sender
_activity_lock() {
  local lock="$1"
  mkdir "$lock" 2>/dev/null && return 0
  if [[ -n "$(find "$lock" -maxdepth 0 -mmin +2 2>/dev/null)" ]]; then
    rmdir "$lock" 2>/dev/null
    mkdir "$lock" 2>/dev/null && return 0
  fi
  return 1
}

# Remove run files of muster processes that are gone
_activity_gc_runs() {
  local f
  for f in "$(_activity_queue_dir)"/.run-*; do
    [[ -f "$f" ]] || continue
    kill -0 "${f##*.run-}" 2>/dev/null || rm -f "$f"
  done
}

# Fire and forget. MUSTER_ACTIVITY_SYNC=1 delivers in the foreground
# (tests); on CI the sender is waited for (the runner may kill background
# jobs at the end of a step) but it doesn't flush older events.
_activity_send() {
  local tok="$1"
  shift
  if [[ -n "${MUSTER_ACTIVITY_SYNC:-}" ]]; then
    _activity_deliver "$tok" "$@"
    return 0
  fi
  local errout=/dev/null
  [[ -n "${MUSTER_DEBUG:-}" ]] && errout=/dev/stderr
  if declare -f _ci_detected >/dev/null 2>&1 && _ci_detected; then
    (_ACT_NO_FLUSH=1 _activity_deliver "$tok" "$@") </dev/null >/dev/null 2>"$errout" &
    wait $! 2>/dev/null || true
    return 0
  fi
  (
    trap '' HUP INT
    _activity_deliver "$tok" "$@"
  ) </dev/null >/dev/null 2>"$errout" &
  disown $! 2>/dev/null || true
  return 0
}
