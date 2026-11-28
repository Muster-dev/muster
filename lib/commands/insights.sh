#!/usr/bin/env bash
# muster/lib/commands/insights.sh — `muster insights`: deploy analytics and
# ranked speed-up suggestions (data: lib/core/insights.sh, timing recorded
# by lib/core/perf.sh during deploys).

source "$MUSTER_ROOT/lib/core/engine.sh"
source "$MUSTER_ROOT/lib/core/perf.sh"
source "$MUSTER_ROOT/lib/core/insights.sh"

_insights_help() {
  echo "Usage: muster insights [service] [flags]"
  echo ""
  echo "How long deploys take, how that changes over time, and what would make"
  echo "them faster. Timing is recorded automatically by every muster deploy."
  echo ""
  echo "Flags:"
  echo "  --days N        Period to report on (default 30; trends compare with the N days before)"
  echo "  --json          Machine-readable output (docs/ENGINE-API.md)"
  echo "  --fix           Apply the safe automatic fixes (asks first)"
  echo "  --yes, -y       With --fix: apply without asking"
  echo "  --all           Show every suggestion (default: top 5)"
  echo "  --rules         List the speed-up rules"
  echo "  -h, --help      Show this help"
  echo ""
  echo "Examples:"
  echo "  muster insights              Whole project, last 30 days"
  echo "  muster insights web --days 7 One service, last week"
  echo "  muster insights --fix        Add missing .dockerignore entries"
}

# ── Glyphs: Unicode when the terminal speaks UTF-8, ASCII otherwise ──
_INS_UTF8=false
_insights_detect_utf8() {
  _INS_UTF8=false
  [[ "${MUSTER_MINIMAL:-false}" == "true" || "${MUSTER_ASCII:-}" == "1" ]] && return 0
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) _INS_UTF8=true ;;
  esac
}

_insights_glyphs() {
  if [[ "$_INS_UTF8" == "true" ]]; then
    _INS_SPARK=("▁" "▂" "▃" "▄" "▅" "▆" "▇" "█")
    _INS_UP="↑" _INS_DOWN="↓" _INS_DOT="·" _INS_RULE="─" _INS_GAP=" "
    _INS_TL="╭" _INS_TR="╮" _INS_BL="╰" _INS_BR="╯" _INS_V="│"
  else
    _INS_SPARK=("_" "." "-" ":" "=" "+" "*" "#")
    _INS_UP="+" _INS_DOWN="-" _INS_DOT="-" _INS_RULE="-" _INS_GAP=""
    _INS_TL="+" _INS_TR="+" _INS_BL="+" _INS_BR="+" _INS_V="|"
  fi
}

# Phase segments of the stacked bar: key|char|label|colour variable
# (labels use _ for spaces: the list is split on whitespace)
_INS_SEGS="preflight|.|preflight|GRAY git_pull|-|git_pull|YELLOW build|#|build|BLUE rollout_wait|>|pod_wait|MAGENTA deploy|=|deploy|ACCENT rollout|~|rollout|WHITE health|+|health|GREEN"

_ins_fmt() { _perf_fmt "$1"; }

# Terminal width: $COLUMNS when set (piped output has no tty to ask), else TERM_COLS
_ins_cols() {
  if [[ "${COLUMNS:-}" =~ ^[0-9]+$ ]] && (( COLUMNS > 0 )); then
    printf '%s' "$COLUMNS"
  else
    printf '%s' "${TERM_COLS:-80}"
  fi
}

# Visible length (ANSI stripped; multibyte-aware in a UTF-8 locale)
_ins_vlen() {
  local s
  s=$(printf '%b' "$1" | sed "s/$(printf '\033')\[[0-9;]*m//g")
  printf '%d' "${#s}"
}

# Right-pad a (possibly coloured) string to N visible columns
_ins_pad() {
  local s="$1" n="$2" v
  v=$(_ins_vlen "$s")
  if (( v < n )); then
    printf '%b%*s' "$s" $(( n - v )) ""
  else
    printf '%b' "$s"
  fi
}

# Sparkline for integer values (oldest first)
_ins_spark() {
  local min="" max="" v out="" i
  for v in "$@"; do
    [[ "$v" =~ ^[0-9]+$ ]] || continue
    [[ -z "$min" || v -lt min ]] && min=$v
    [[ -z "$max" || v -gt max ]] && max=$v
  done
  [[ -z "$min" ]] && return 0
  for v in "$@"; do
    [[ "$v" =~ ^[0-9]+$ ]] || continue
    if (( max == min )); then
      i=3
    else
      i=$(( ( (v - min) * 14 / (max - min) + 1 ) / 2 ))
    fi
    (( i > 7 )) && i=7
    out="${out}${_INS_SPARK[$i]}"
  done
  printf '%s' "$out"
}

# Stacked bar: _ins_bar WIDTH "key=secs key=secs ..." [plain]
# Segment widths by largest remainder; a non-zero phase gets at least one
# cell when there is room. Prints the coloured (or plain) bar.
_ins_bar() {
  local width="$1" kv="$2" plain="${3:-}" total=0 seg key ch lbl col v
  local keys=() chars=() cols=() vals=() lens=() rems=()
  for seg in $_INS_SEGS; do
    IFS='|' read -r key ch lbl col <<<"$seg"
    v=0
    case " $kv " in
      *" ${key}="*) v="${kv#*"${key}="}"; v="${v%% *}" ;;
    esac
    [[ "$v" =~ ^[0-9]+$ ]] || v=0
    keys[${#keys[@]}]="$key"; chars[${#chars[@]}]="$ch"; cols[${#cols[@]}]="$col"; vals[${#vals[@]}]="$v"
    total=$(( total + v ))
  done
  (( total == 0 || width < 1 )) && return 0
  local i=0 used=0 n=${#keys[@]}
  while (( i < n )); do
    lens[$i]=$(( vals[i] * width / total ))
    rems[$i]=$(( vals[i] * width % total ))
    if (( vals[i] > 0 && lens[i] == 0 )); then
      lens[$i]=1; rems[$i]=0
    fi
    used=$(( used + lens[i] ))
    i=$(( i + 1 ))
  done
  # Give leftover cells to the largest remainders; take extra from the largest segment
  while (( used < width )); do
    local best=-1 bi=0
    i=0
    while (( i < n )); do
      if (( vals[i] > 0 && rems[i] > best )); then best=${rems[$i]}; bi=$i; fi
      i=$(( i + 1 ))
    done
    lens[$bi]=$(( lens[bi] + 1 )); rems[$bi]=-1; used=$(( used + 1 ))
  done
  while (( used > width )); do
    local big=0 bi=0
    i=0
    while (( i < n )); do
      if (( lens[i] > big )); then big=${lens[$i]}; bi=$i; fi
      i=$(( i + 1 ))
    done
    lens[$bi]=$(( lens[bi] - 1 )); used=$(( used - 1 ))
  done
  local out="" fill c
  i=0
  while (( i < n )); do
    if (( lens[i] > 0 )); then
      printf -v fill '%*s' "${lens[$i]}" ""
      fill="${fill// /${chars[$i]}}"
      if [[ "$plain" == "plain" ]]; then
        out="${out}${fill}"
      else
        eval "c=\"\${${cols[$i]}:-}\""
        out="${out}${c}${fill}${RESET}"
      fi
    fi
    i=$(( i + 1 ))
  done
  printf '%b' "$out"
}

# Legend for the phases that appear in the report, wrapped to WIDTH;
# continuation lines are indented by INDENT. Usage: _ins_legend "keys" width indent
_ins_legend() {
  local present=" $1 " width="${2:-76}" indent="${3:-0}" seg key ch lbl col c out="" len=0 item
  for seg in $_INS_SEGS; do
    IFS='|' read -r key ch lbl col <<<"$seg"
    [[ "$present" == *" ${key} "* ]] || continue
    eval "c=\"\${${col}:-}\""
    item="${ch} ${lbl//_/ }"
    if (( len > 0 && len + 2 + ${#item} > width )); then
      out="${out}\n$(printf '%*s' "$indent" "")"
      len=0
    fi
    (( len > 0 )) && { out="${out}  "; len=$(( len + 2 )); }
    out="${out}${c}${ch}${RESET} ${lbl//_/ }"
    len=$(( len + ${#item} ))
  done
  printf '%b' "$out"
}

# Display label of a phase key (matches the legend)
_ins_phase_label() {
  local seg key ch lbl col
  for seg in $_INS_SEGS; do
    IFS='|' read -r key ch lbl col <<<"$seg"
    [[ "$key" == "$1" ]] && { printf '%s' "${lbl//_/ }"; return; }
  done
  printf '%s' "${1//_/ }"
}

# Wrap text to WIDTH, prefixing every line with INDENT spaces
_ins_wrap() {
  local width="$1" indent="$2" text="$3" pad
  (( width < 20 )) && width=20
  printf -v pad '%*s' "$indent" ""
  printf '%s\n' "$text" | fold -s -w "$width" | sed "s/^/${pad}/; s/[[:space:]]*$//"
}

_ins_trend() {
  local pct="$1" plain="${2:-}"
  [[ "$pct" =~ ^-?[0-9]+$ ]] || return 0
  if (( pct >= 5 )); then
    [[ "$plain" == "plain" ]] && { printf '%s%d%% slower' "$_INS_UP" "$pct"; return; }
    printf '%b%s%s%d%% slower%b' "$RED" "$_INS_UP" "$_INS_GAP" "$pct" "$RESET"
  elif (( pct <= -5 )); then
    [[ "$plain" == "plain" ]] && { printf '%s%d%% faster' "$_INS_DOWN" "${pct#-}"; return; }
    printf '%b%s%s%d%% faster%b' "$GREEN" "$_INS_DOWN" "$_INS_GAP" "${pct#-}" "$RESET"
  else
    [[ "$plain" == "plain" ]] && { printf 'steady'; return; }
    printf '%bsteady%b' "$DIM" "$RESET"
  fi
}

_ins_pct() { awk -v r="$1" 'BEGIN { if (r == "" || r == "null") print "-"; else printf "%d%%", r * 100 + 0.5 }'; }

cmd_insights() {
  local svc="" days=30 json=false fix=false yes=false show_all=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) _insights_help; return 0 ;;
      --days)
        [[ "${2:-}" =~ ^[0-9]+$ ]] && (( ${2} > 0 && ${2} <= 3650 )) || { err "--days needs a number of days (1-3650)"; return 1; }
        days="$2"; shift 2 ;;
      --days=*)
        days="${1#--days=}"
        [[ "$days" =~ ^[0-9]+$ ]] && (( days > 0 && days <= 3650 )) || { err "--days needs a number of days (1-3650)"; return 1; }
        shift ;;
      --json) json=true; shift ;;
      --fix) fix=true; shift ;;
      --yes|-y) yes=true; shift ;;
      --all|-a) show_all=true; shift ;;
      --rules)
        _insights_list_rules | while IFS='|' read -r _id _title; do
          printf '  %-20s %s\n' "$_id" "$_title"
        done
        return 0 ;;
      --*)
        err "Unknown flag: $1"
        echo "Run 'muster insights --help' for usage."
        return 1 ;;
      *)
        [[ -n "$svc" ]] && { err "One service at a time (got ${svc} and $1)"; return 1; }
        svc="$1"; shift ;;
    esac
  done

  load_config
  if [[ "$json" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "read" || return 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    err "muster insights needs jq (brew install jq / apt install jq)"
    return 1
  fi
  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"

  if [[ -n "$svc" ]]; then
    if ! config_services | grep -qxF "$svc"; then
      if ! grep -qF "\"service\":$(_json_str "$svc")" "${project_dir}/.muster/logs/deploy-events.log" 2>/dev/null; then
        if [[ "$json" == "true" ]]; then
          printf '{"error":"unknown_service","service":%s}\n' "$(_json_str "$svc")"
        else
          err "Unknown service: ${svc}"
        fi
        return 1
      fi
    fi
  fi

  local doc
  doc=$(_insights_json "$project_dir" "$days" "$svc") || doc=""
  if [[ -z "$doc" ]]; then
    if [[ "$json" == "true" ]]; then
      printf '{"error":"insights_failed"}\n'
    else
      err "Couldn't read deploy history (.muster/logs/deploy-events.log)"
    fi
    return 1
  fi

  if [[ "$json" == "true" ]]; then
    printf '%s\n' "$doc"
    return 0
  fi

  _insights_detect_utf8
  _insights_glyphs

  if [[ "$fix" == "true" ]]; then
    _insights_apply_fixes "$project_dir" "$doc" "$yes"
    return $?
  fi

  if [[ "${MUSTER_MINIMAL:-false}" == "true" ]]; then
    _insights_render_minimal "$doc" "$show_all"
  else
    _insights_render "$doc" "$show_all"
  fi
}

# ── Full report ──
_insights_render() {
  local doc="$1" show_all="$2" cols
  cols=$(_ins_cols)
  local W=$(( cols - 4 ))
  (( W > 76 )) && W=76
  (( W < 40 )) && W=40
  local project days svc_filter
  IFS=$'\x1f' read -r project days svc_filter <<<"$(printf '%s' "$doc" | jq -r '[.project, (.days | tostring), (.service_filter // "")] | join("\u001f")')"

  local rule
  printf -v rule '%*s' "$W" ""
  rule="${rule// /${_INS_RULE}}"
  echo ""
  printf '  %b%bDeploy insights%b %b%s %s last %s days%s%b\n' "$BOLD" "$ACCENT_BRIGHT" "$RESET" "$DIM" \
    "$project" "$_INS_DOT" "$days" "${svc_filter:+ $_INS_DOT $svc_filter}" "$RESET"
  printf '  %b%s%b\n' "$GRAY" "$rule" "$RESET"

  local deploys ok failed rate total timed med prev_med fast fast_s slow slow_s rbs
  # shellcheck disable=SC2034  # ok/failed: read to keep the field order
  IFS=$'\x1f' read -r deploys ok failed rate total timed med prev_med fast fast_s slow slow_s rbs <<<"$(printf '%s' "$doc" | jq -r '.summary
    | [.deploys, .ok, .failed, (.success_rate // ""), .total_seconds, .timed, (.median_seconds // ""), (.previous.median_seconds // ""),
       (.fastest.service // ""), (.fastest.median_seconds // ""), (.slowest.service // ""), (.slowest.median_seconds // ""), .rollbacks]
    | map(tostring) | join("\u001f")')"

  if [[ "$deploys" == "0" ]]; then
    echo ""
    printf '  No deploys in the last %s days.\n' "$days"
    printf '  %bTiming is recorded automatically — run muster deploy, then check back.%b\n' "$DIM" "$RESET"
    echo ""
    return 0
  fi

  # Summary card
  local trend="" cardw=$(( cols - 4 ))
  (( cardw > 56 )) && cardw=56
  (( cardw < 10 )) && cardw=10
  if [[ "$med" =~ ^[0-9]+$ && "$prev_med" =~ ^[0-9]+$ ]] && (( prev_med > 0 )); then
    trend=$(_ins_trend "$(( (med - prev_med) * 100 / prev_med ))")
  fi
  local l1 l2 l3
  l1="${BOLD}${deploys}${RESET} deploys   ${BOLD}$(_ins_pct "$rate")${RESET} success"
  [[ -n "$med" ]] && l1="${l1}   median ${BOLD}$(_ins_fmt "$med")${RESET}${trend:+ $trend}"
  l2="$(_ins_fmt "$total") deploying ${_INS_DOT} ${rbs} rollback$( [[ "$rbs" == "1" ]] || echo s)"
  (( timed < deploys )) && l2="${l2} ${_INS_DOT} timed ${timed}/${deploys}"
  l3=""
  if [[ -n "$fast" && -n "$slow" ]]; then
    l3="fastest ${fast} $(_ins_fmt "$fast_s") ${_INS_DOT} slowest ${slow} $(_ins_fmt "$slow_s")"
  fi
  local inner hline line
  inner=$(( cardw - 4 ))
  printf -v hline '%*s' $(( cardw - 2 )) ""
  hline="${hline// /${_INS_RULE}}"
  echo ""
  printf '  %b%s%s%s%b\n' "$GRAY" "$_INS_TL" "$hline" "$_INS_TR" "$RESET"
  for line in "$l1" "$l2" "$l3"; do
    [[ -z "$line" ]] && continue
    if (( $(_ins_vlen "$line") > inner )); then
      # Too narrow for the card line: plain truncated text
      line=$(printf '%b' "$line" | sed "s/$(printf '\033')\[[0-9;]*m//g")
      line="${line:0:$inner}"
    fi
    printf '  %b%s%b %s %b%s%b\n' "$GRAY" "$_INS_V" "$RESET" "$(_ins_pad "$line" "$inner")" "$GRAY" "$_INS_V" "$RESET"
  done
  printf '  %b%s%s%s%b\n' "$GRAY" "$_INS_BL" "$hline" "$_INS_BR" "$RESET"
  if (( total > 0 )); then
    printf '  You spent %b%s%b waiting on deploys in the last %s days.\n' "$BOLD" "$(_ins_fmt "$total")" "$RESET" "$days"
  fi
  if (( timed == 0 )); then
    printf '  %bPhase timing starts with your next deploy (older events have none).%b\n' "$DIM" "$RESET"
  fi
  # Time spent deploying per week
  local weekly busiest
  IFS=$'\x1f' read -r weekly busiest <<<"$(printf '%s' "$doc" | jq -r '.summary.weekly // [] |
    [(map(.seconds | tostring) | join(" ")), (max_by(.seconds) // {} | .seconds // 0 | tostring)] | join("\u001f")')"
  local nweeks
  nweeks=$(printf '%s' "$weekly" | wc -w | tr -d ' ')
  if (( nweeks >= 2 && timed > 0 )); then
    # shellcheck disable=SC2086  # numbers only
    printf '  %bweekly%b %b%s%b  %b%s weeks %s busiest %s%b\n' "$DIM" "$RESET" "$ACCENT" "$(_ins_spark $weekly)" "$RESET" \
      "$DIM" "$nweeks" "$_INS_DOT" "$(_ins_fmt "$busiest")" "$RESET"
  fi

  # Services
  echo ""
  printf '  %bServices%b\n' "$BOLD" "$RESET"
  local max_med
  max_med=$(printf '%s' "$doc" | jq -r '[.services[].phases // {} | [.[]] | add // 0] | max // 0')
  local lab=13 barw
  barw=$(( W - lab - 24 ))
  (( barw > 40 )) && barw=40
  (( barw < 10 )) && barw=10
  local present=""
  local row
  while IFS=$'\x1f' read -r row; do
    [[ -z "$row" ]] && continue
    local s n_dep pw srate m p95 tpct mttr rbr spark_vals phases_kv phase_total slow_name slow_s slow_share
    IFS=$'\x1f' read -r s n_dep pw srate m p95 tpct mttr rbr spark_vals phases_kv phase_total slow_name slow_s slow_share <<<"$row"
    local name="$s"
    (( ${#name} > lab - 1 )) && name="${name:0:$(( lab - 2 ))}~"
    local head
    head="${BOLD}$(_ins_pad "$name" "$lab")${RESET}"
    if [[ -n "$m" ]]; then
      head="${head}median ${BOLD}$(_ins_fmt "$m")${RESET} ${_INS_DOT} p95 $(_ins_fmt "$p95")"
      [[ -n "$tpct" ]] && head="${head} ${_INS_DOT} $(_ins_trend "$tpct")"
    else
      head="${head}${DIM}no timing yet${RESET}"
    fi
    printf '  %b\n' "$head"
    local sub
    sub="${n_dep} deploy$( [[ "$n_dep" == "1" ]] || echo s) ${_INS_DOT} ${pw}/wk ${_INS_DOT} $(_ins_pct "$srate") ok"
    local rec=""
    [[ -n "$mttr" ]] && rec="MTTR $(_ins_fmt "$mttr")"
    [[ -n "$rbr" && "$rbr" != "0" ]] && rec="${rec}${rec:+ ${_INS_DOT} }rollbacks $(_ins_pct "$rbr")"
    if [[ -n "$spark_vals" ]]; then
      local sp
      # shellcheck disable=SC2086  # numbers only
      sp=$(_ins_spark $spark_vals)
      printf '  %*s%b%s%b  %b%s%b\n' "$lab" "" "$ACCENT" "$sp" "$RESET" "$DIM" "$sub" "$RESET"
    else
      printf '  %*s%b%s%b\n' "$lab" "" "$DIM" "$sub" "$RESET"
    fi
    if [[ -n "$phases_kv" && "$phase_total" =~ ^[0-9]+$ ]] && (( phase_total > 0 )); then
      local bw=$barw
      if [[ "$max_med" =~ ^[0-9]+$ ]] && (( max_med > 0 )); then
        # Length shows relative deploy time; a floor keeps the split readable
        bw=$(( barw * phase_total / max_med ))
        (( bw < 12 )) && bw=12
        (( bw > barw )) && bw=$barw
      fi
      local k
      for k in $phases_kv; do
        [[ "${k#*=}" != "0" ]] && present="${present} ${k%%=*}"
      done
      printf '  %*s%s  %b%s %s (%s)%b\n' "$lab" "" "$(_ins_bar "$bw" "$phases_kv")" "$DIM" \
        "$(_ins_phase_label "$slow_name")" "$(_ins_fmt "$slow_s")" "$(_ins_pct "$slow_share")" "$RESET"
    fi
    [[ -n "$rec" ]] && printf '  %*s%b%s%b\n' "$lab" "" "$DIM" "$rec" "$RESET"
  done < <(printf '%s' "$doc" | jq -r '.services | sort_by(-(.median_seconds // 0))[]
    | [.service, (.deploys | tostring), (.per_week | tostring), (.success_rate // "" | tostring),
       (.median_seconds // "" | tostring), (.p95_seconds // "" | tostring), (.trend_pct // "" | tostring),
       (.mttr_seconds // "" | tostring), (.rollback_rate // "" | tostring), (.durations | map(tostring) | join(" ")),
       (.phases // {} | to_entries | map("\(.key)=\(.value)") | join(" ")),
       (.phases // {} | [.[]] | add // 0 | tostring),
       (.slowest_phase.name // ""), (.slowest_phase.seconds // "" | tostring), (.slowest_phase.share // "" | tostring)]
    | join("\u001f")')
  if [[ -n "$present" ]]; then
    printf '  %*s%b\n' "$lab" "" "$(_ins_legend "$present" $(( W - lab )) $(( lab + 2 )))"
  fi

  # Speed-up suggestions
  local n_sug
  n_sug=$(printf '%s' "$doc" | jq '.suggestions | length')
  echo ""
  if [[ "$n_sug" == "0" ]]; then
    printf '  %bSpeed-ups%b\n' "$BOLD" "$RESET"
    if (( timed < 3 )); then
      printf '  %bNot enough timed deploys yet — suggestions appear after a few deploys.%b\n' "$DIM" "$RESET"
    else
      printf '  %b✓%b Nothing obvious to speed up. Nice.\n' "$GREEN" "$RESET"
    fi
    echo ""
    return 0
  fi
  local limit=5
  [[ "$show_all" == "true" ]] && limit=1000
  printf '  %b%s%b%*s%b%s%b\n' "$BOLD" "Speed-ups" "$RESET" $(( W - 9 - 19 )) "" "$DIM" "est. saved / month" "$RESET"
  local idx=0 auto_any
  auto_any=$(printf '%s' "$doc" | jq -r 'any(.suggestions[]; .auto_fix != null)')
  while IFS=$'\x1f' read -r row; do
    [[ -z "$row" ]] && continue
    idx=$(( idx + 1 ))
    local title why spm label cmd snippet auto save
    IFS=$'\x1f' read -r title why spm label cmd snippet auto <<<"$row"
    save="~$(_ins_fmt "$spm")"
    local tw=$(( W - 4 - ${#save} - 2 ))
    local t1 trest
    t1=$(printf '%s\n' "$title" | fold -s -w "$tw" | head -1 | sed 's/[[:space:]]*$//')
    trest=$(printf '%s\n' "$title" | fold -s -w "$tw" | tail -n +2)
    printf '  %b%d.%b %b%s%b%*s%b%s%b\n' "$ACCENT" "$idx" "$RESET" "$BOLD" "$t1" "$RESET" \
      $(( W - 4 - ${#t1} - ${#save} + (idx >= 10 ? -1 : 0) )) "" "$GREEN" "$save" "$RESET"
    [[ -n "$trest" ]] && printf '%s\n' "$trest" | while IFS= read -r _l; do printf '     %b%s%b\n' "$BOLD" "$_l" "$RESET"; done
    printf '%b' "$DIM"
    _ins_wrap $(( W - 3 )) 5 "$why"
    printf '%b' "$RESET"
    [[ -n "$label" ]] && _ins_wrap $(( W - 3 )) 5 "Fix: ${label}"
    if [[ -n "$snippet" && "$auto" != "dockerignore" ]]; then
      printf '%s\n' "$snippet" | sed 's/\\n/\n/g' | fold -s -w $(( W - 5 )) | while IFS= read -r _l; do
        printf '       %b%s%b\n' "$ACCENT" "$_l" "$RESET"
      done
    fi
    [[ -n "$cmd" ]] && _ins_wrap $(( W - 3 )) 5 "Run: ${cmd}"
    echo ""
  done < <(printf '%s' "$doc" | jq -r --argjson n "$limit" '.suggestions[:$n][]
    | [.title, .why, (.savings_per_month_seconds | tostring),
       (.fix.label // ""), (.fix.command // ""), ((.fix.snippet // "") | gsub("\n"; "\\n")), (.auto_fix // "")]
    | join("\u001f")')
  if (( n_sug > limit )); then
    printf '  %b+%d more (muster insights --all)%b\n\n' "$DIM" $(( n_sug - limit )) "$RESET"
  fi
  if [[ "$auto_any" == "true" ]]; then
    printf '  %bSafe fixes available: muster insights --fix%b\n\n' "$DIM" "$RESET"
  fi
}

# ── Plain report (--minimal): stable, greppable, ASCII ──
_insights_render_minimal() {
  local doc="$1" show_all="$2" limit=5
  [[ "$show_all" == "true" ]] && limit=1000
  printf '%s' "$doc" | jq -r --argjson n "$limit" '
    def fmt: (. // 0 | floor) as $s
      | if $s >= 172800 then "\($s / 86400 | floor)d \((($s % 86400) / 3600 | floor))h"
        elif $s >= 3600 then "\($s / 3600 | floor)h \((($s % 3600) / 60 | floor) | tostring | if length < 2 then "0" + . else . end)m"
        elif $s >= 60 then "\($s / 60 | floor)m\(($s % 60) | tostring | if length < 2 then "0" + . else . end)s"
        else "\($s)s" end;
    def pct: if . == null then "-" else "\((. * 100 + 0.5) | floor)%" end;
    def trend: if . == null then "" elif . >= 5 then " (+\(.)% slower)" elif . <= -5 then " (\(.)% faster)" else " (steady)" end;
    "insights: \(.project) last \(.days) days\(if .service_filter then " (\(.service_filter))" else "" end)",
    (.summary | "deploys: \(.deploys)  success: \(.success_rate | pct)  total: \(.total_seconds | fmt)  median: \(if .median_seconds then (.median_seconds | fmt) else "-" end)  rollbacks: \(.rollbacks)"),
    (.summary | if .fastest then "fastest: \(.fastest.service) \(.fastest.median_seconds | fmt)  slowest: \(.slowest.service) \(.slowest.median_seconds | fmt)" else empty end),
    (if .summary.total_seconds > 0 then "You spent \(.summary.total_seconds | fmt) waiting on deploys in the last \(.days) days." else empty end),
    (.services | sort_by(-(.median_seconds // 0))[]
      | "service \(.service): deploys=\(.deploys) per_week=\(.per_week) success=\(.success_rate | pct) median=\(if .median_seconds then (.median_seconds | fmt) else "-" end) p95=\(if .p95_seconds then (.p95_seconds | fmt) else "-" end)\(.trend_pct | trend) mttr=\(if .mttr_seconds then (.mttr_seconds | fmt) else "-" end) rollbacks=\(.rollback_rate | pct)\(if .slowest_phase then " slowest=\(.slowest_phase.name) \(.slowest_phase.seconds | fmt)" else "" end)"),
    (if (.suggestions | length) == 0 then "suggestions: none" else empty end),
    (.suggestions[:$n] | to_entries[]
      | "suggestion \(.key + 1): [\(.value.id)] \(.value.title) (saves ~\(.value.savings_per_month_seconds | fmt)/month)",
        "  why: \(.value.why)",
        (if .value.fix.label then "  fix: \(.value.fix.label)" else empty end),
        (if .value.fix.command then "  run: \(.value.fix.command)" else empty end),
        (if (.value.fix.snippet // "") != "" and .value.auto_fix == null then (.value.fix.snippet | split("\n")[] | "    \(.)") else empty end))'
}

# ── --fix: safe automatic fixes (today: .dockerignore entries) ──
_insights_apply_fixes() {
  local dir="$1" doc="$2" yes="$3" entries
  entries=$(printf '%s' "$doc" | jq -r '[.suggestions[] | select(.auto_fix == "dockerignore") | .fix.snippet // "" | split("\n")[]]
    | map(select(length > 0)) | unique | join(" ")')
  if [[ -z "$entries" ]]; then
    local manual
    manual=$(printf '%s' "$doc" | jq '.suggestions | length')
    info "Nothing to fix automatically."
    [[ "$manual" != "0" ]] && printf '  %b%s suggestion%s need%s a manual change — see muster insights%b\n' "$DIM" "$manual" \
      "$( [[ "$manual" == "1" ]] || echo s)" "$( [[ "$manual" == "1" ]] && echo s)" "$RESET"
    return 0
  fi
  printf '  %bFix:%b add to .dockerignore: %s\n' "$BOLD" "$RESET" "$entries"
  printf '  %bKeeps them out of the Docker build context (smaller, faster, better cached builds).%b\n' "$DIM" "$RESET"
  if [[ "$yes" != "true" ]]; then
    if [[ ! -t 0 ]]; then
      printf '  %b!%b Not applied (no terminal to confirm) — run: muster insights --fix --yes\n' "$YELLOW" "$RESET"
      return 0
    fi
    printf '  Apply? [y/N] '
    local ans=""
    IFS= read -r ans || ans=""
    if [[ ! "$ans" =~ ^[Yy] ]]; then
      info "Skipped."
      return 0
    fi
  fi
  local n list=()
  read -r -a list <<<"$entries"   # no globbing: entries like *.log stay literal
  n=$(_insights_fix_dockerignore "$dir" "${list[@]}")
  ok "Added ${n} entr$( [[ "$n" == "1" ]] && echo y || echo ies) to .dockerignore"
  return 0
}
