#!/usr/bin/env bash
# muster/lib/commands/history.sh — Deploy history tracking and display

source "$MUSTER_ROOT/lib/core/engine.sh"
declare -f _activity_note >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/activity.sh"

# ── Event logger ──
# Appends a structured line to deploy-events.log
# Usage: _history_log_event "service" "action" "status" [commit] [version] [image] [strategy]
#   action: deploy | rollback | promote | abort
#   status: ok | failed | cancelled
_history_log_event() {
  local svc="$1" action="$2" status="$3" commit="${4:-}"
  local version="${5:-}" image="${6:-}" strategy="${7:-}"
  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"
  local log_dir="${project_dir}/.muster/logs"
  mkdir -p "$log_dir"
  local ts
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  local source="${MUSTER_DEPLOY_SOURCE:-}"
  local extra=""
  [[ -n "$source" ]] && extra="${extra},\"source\":$(_json_str "$source")"
  [[ -n "$version" ]] && extra="${extra},\"version\":$(_json_str "$version")"
  [[ -n "$image" ]] && extra="${extra},\"image\":$(_json_str "$image")"
  [[ -n "$strategy" ]] && extra="${extra},\"strategy\":$(_json_str "$strategy")"
  [[ "${_HISTORY_SNAPSHOT:-}" == "1" ]] && extra="${extra},\"snapshot\":true"
  # Phase timing for the service being deployed (lib/core/perf.sh): duration,
  # exit_code, phases, cache, rollout_steps — additive, deploy events only
  if [[ "$action" == "deploy" && "${_PERF_ON:-false}" == "true" ]] && declare -F _perf_event_json >/dev/null 2>&1; then
    _PERF_END=$(date +%s)
    extra="${extra}$(_perf_event_json "$status")"
    _PERF_PREFLIGHT_USED=true   # only the run's first service carries preflight
  fi
  # "unhealthy" = the hook succeeded but the health check failed
  [[ "$status" == "unhealthy" && "$extra" != *'"health":'* ]] && extra="${extra},\"health\":\"unhealthy\""
  printf '{"ts":"%s","service":%s,"action":%s,"status":%s,"commit":%s%s}\n' \
    "$ts" "$(_json_str "$svc")" "$(_json_str "$action")" "$(_json_str "$status")" "$(_json_str "$commit")" "$extra" \
    >> "${log_dir}/deploy-events.log"
  # Fleet Cloud activity (one event per command, sent by _activity_finish)
  _activity_note "$svc" "$action" "$status" "$version" "$image" "$strategy" 2>/dev/null || true
}

# ── History display ──
cmd_history() {
  local show_all=false
  local filter=""
  local _json_mode=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h)
        echo "Usage: muster history [flags] [service]"
        echo ""
        echo "Show deploy and rollback event history."
        echo ""
        echo "Flags:"
        echo "  --all, -a       Show full history (not just recent)"
        echo "  --json          Output as JSON"
        echo "  -h, --help      Show this help"
        echo ""
        echo "Examples:"
        echo "  muster history             Recent events"
        echo "  muster history --all       Full history"
        echo "  muster history api         Events for api only"
        echo "  muster history --json      JSON output"
        return 0
        ;;
      --all|-a) show_all=true; shift ;;
      --json) _json_mode=true; shift ;;
      --*)
        _unknown_flag "$1" history
        return 1
        ;;
      *)
        filter="$1"
        shift
        ;;
    esac
  done

  # Auth gate: JSON mode requires valid token
  if [[ "$_json_mode" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "read" || return 1
  fi

  load_config
  if [[ -n "$filter" && "$_json_mode" != "true" ]] && ! _in_list "$filter" "$(config_services)"; then
    _unknown_service "$filter"
    return 1
  fi

  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"
  local log_file="${project_dir}/.muster/logs/deploy-events.log"

  if [[ ! -f "$log_file" ]]; then
    if [[ "$_json_mode" == "true" ]]; then
      printf '[]\n'
      return 0
    fi
    info "No deploy history found."
    return 0
  fi

  # Read events into arrays (bash 3.2 compatible)
  local timestamps=()
  local services=()
  local actions=()
  local statuses=()
  local commits=()
  local sources=()
  local versions=() images=() strategies=()
  local perfs=()   # ,"duration":…,"phases":{…} — additive fields (JSON only)

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue

    local ts="" svc="" action="" status=""

    local commit=""

    local source="" version="" image="" strategy="" perf=""

    if [[ "$line" == "{"* ]]; then
      # NDJSON format
      local _parsed
      _parsed=$(printf '%s' "$line" | jq -r '[.ts,.service,.action,.status,.commit // "",.source // "",.version // "",.image // "",.strategy // "",
        ({duration, exit_code, phases, cache} | with_entries(select(.value != null)) | tojson)] | join("|")' 2>/dev/null) || continue
      [[ -z "$_parsed" ]] && continue
      ts="${_parsed%%|*}"; local _r="${_parsed#*|}"
      svc="${_r%%|*}"; _r="${_r#*|}"
      action="${_r%%|*}"; _r="${_r#*|}"
      status="${_r%%|*}"; _r="${_r#*|}"
      commit="${_r%%|*}"; _r="${_r#*|}"
      source="${_r%%|*}"; _r="${_r#*|}"
      version="${_r%%|*}"; _r="${_r#*|}"
      image="${_r%%|*}"; _r="${_r#*|}"
      strategy="${_r%%|*}"; perf="${_r#*|}"
    elif [[ "$line" == *"|"* ]]; then
      # Legacy pipe-delimited: YYYY-MM-DD HH:MM:SS|service|action|status[|commit]
      ts="${line%%|*}"
      local rest="${line#*|}"
      svc="${rest%%|*}"
      rest="${rest#*|}"
      action="${rest%%|*}"
      rest="${rest#*|}"
      if [[ "$rest" == *"|"* ]]; then
        status="${rest%%|*}"
        commit="${rest#*|}"
      else
        status="$rest"
      fi
    elif [[ "$line" =~ ^\[([0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2})\]\ ([A-Z]+)\ ([A-Z]+):\ (.+) ]]; then
      # Legacy format: [YYYY-MM-DD HH:MM:SS] ACTION STATUS: service
      ts="${BASH_REMATCH[1]}"
      action="${BASH_REMATCH[2]}"
      status="${BASH_REMATCH[3]}"
      svc="${BASH_REMATCH[4]}"
      # Normalize legacy values
      action=$(printf '%s' "$action" | tr '[:upper:]' '[:lower:]')
      status=$(printf '%s' "$status" | tr '[:upper:]' '[:lower:]')
      # Skip START entries — only show results
      [[ "$action" == *"start"* ]] && continue
      [[ "$status" == "start" ]] && continue
    else
      continue
    fi

    # Apply service filter
    if [[ -n "$filter" && "$svc" != "$filter" ]]; then
      continue
    fi

    timestamps[${#timestamps[@]}]="$ts"
    services[${#services[@]}]="$svc"
    actions[${#actions[@]}]="$action"
    statuses[${#statuses[@]}]="$status"
    commits[${#commits[@]}]="$commit"
    sources[${#sources[@]}]="$source"
    versions[${#versions[@]}]="$version"
    images[${#images[@]}]="$image"
    strategies[${#strategies[@]}]="$strategy"
    perfs[${#perfs[@]}]="$perf"
  done < "$log_file"

  local count=${#timestamps[@]}

  if (( count == 0 )); then
    if [[ "$_json_mode" == "true" ]]; then
      printf '[]\n'
      return 0
    fi
    if [[ -n "$filter" ]]; then
      info "No history found for '${filter}'."
    else
      info "No deploy history found."
    fi
    return 0
  fi

  # Determine range to display
  local start=0
  if [[ "$show_all" == "false" && $count -gt 20 ]]; then
    start=$(( count - 20 ))
  fi

  # ── JSON output ──
  if [[ "$_json_mode" == "true" ]]; then
    printf '['
    local _jfirst=true
    local i
    for (( i = start; i < count; i++ )); do
      $_jfirst || printf ','
      _jfirst=false
      # Escape values for JSON safety
      local _jts="${timestamps[$i]}"
      local _jsvc="${services[$i]}"
      local _jact="${actions[$i]}"
      local _jst="${statuses[$i]}"
      local _jcm="${commits[$i]}"
      local _jsrc="${sources[$i]:-}"
      # duration/exit_code/phases/cache when the event recorded them (else null)
      local _jperf="${perfs[$i]:-}" _jpx='{}'
      [[ "$_jperf" == "{"*"}" ]] && _jpx="$_jperf"
      printf '{"timestamp":%s,"service":%s,"action":%s,"status":%s,"commit":%s,"source":%s,"version":%s,"image":%s,"strategy":%s,%s}' \
        "$(_json_str "$_jts")" "$(_json_str "$_jsvc")" "$(_json_str "$_jact")" "$(_json_str "$_jst")" \
        "$(_json_str "$_jcm")" "$(_json_str "${_jsrc:-local}")" "$(_json_str_or_null "${versions[$i]:-}")" \
        "$(_json_str_or_null "${images[$i]:-}")" "$(_json_str_or_null "${strategies[$i]:-}")" \
        "$(printf '%s' "$_jpx" | jq -c '{duration: (.duration // null), exit_code: (.exit_code // null), phases: (.phases // null), cache: (.cache // null)}' 2>/dev/null | sed 's/^{//; s/}$//' || printf '"duration":null,"exit_code":null,"phases":null,"cache":null')"
    done
    printf ']\n'
    return 0
  fi

  # ── TUI output ──
  local project
  project=$(config_get '.project')

  echo ""
  printf '%b\n' "  ${BOLD}${ACCENT_BRIGHT}Deploy History${RESET} ${DIM}${project}${RESET}"
  if [[ -n "$filter" ]]; then
    printf '%b\n' "  ${DIM}Filtered: ${filter}${RESET}"
  fi
  echo ""

  # Table header
  printf "  ${BOLD}%-20s  %-12s  %-10s  %-9s  %-9s${RESET}\n" "TIMESTAMP" "SERVICE" "ACTION" "STATUS" "COMMIT"
  printf "  ${DIM}%-20s  %-12s  %-10s  %-9s  %-9s${RESET}\n" "--------------------" "------------" "----------" "---------" "---------"

  local i
  for (( i = start; i < count; i++ )); do
    local ts="${timestamps[$i]}"
    local svc="${services[$i]}"
    local action="${actions[$i]}"
    local st="${statuses[$i]}"
    local cm="${commits[$i]}"
    # Version (strategy deploys, promote/abort) reads better than a bare SHA
    [[ -n "${versions[$i]:-}" ]] && cm="${versions[$i]}"

    local color="$RESET"
    if [[ "$st" == "ok" ]]; then
      color="$GREEN"
    elif [[ "$st" == "failed" ]]; then
      color="$RED"
    elif [[ "$st" == "unhealthy" ]]; then
      color="$YELLOW"
    fi

    local src="${sources[$i]:-}"
    if [[ -n "$src" ]]; then
      printf "  %-20s  %-12s  %-10s  ${color}%-9s${RESET}  ${DIM}%-9s${RESET}  ${DIM}via %s${RESET}\n" "$ts" "$svc" "$action" "$st" "$cm" "$src"
    else
      printf "  %-20s  %-12s  %-10s  ${color}%-9s${RESET}  ${DIM}%-9s${RESET}\n" "$ts" "$svc" "$action" "$st" "$cm"
    fi
  done

  echo ""
  if [[ "$show_all" == "false" && $start -gt 0 ]]; then
    printf '%b\n' "  ${DIM}Showing last 20 of ${count} events. Use --all to see all.${RESET}"
    echo ""
  fi
}
