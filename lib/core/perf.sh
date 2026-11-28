#!/usr/bin/env bash
# muster/lib/core/perf.sh — Deploy phase timing (read by `muster insights`)
#
# The deploy command brackets each phase of a service deploy with
# _perf_start/_perf_stop. When the deploy event is written to
# .muster/logs/deploy-events.log, _history_log_event appends the timing as
# additive fields (only for action "deploy" while a service is being timed):
#
#   "run_id":"20261128T101500-4242", "duration":95, "exit_code":0,
#   "health":"healthy", "failed_phase":"hook",
#   "phases":{"preflight":2,"git_pull":3,"hook":70,"build":40,"image_pull":12,
#             "rollout_wait":15,"rollout":20,"health":5,"total":95},
#   "cache":{"steps":12,"cached":10,"ratio":0.83,"context_bytes":123456,
#            "buildkit":true,"build_source":"log"},
#   "rollout_steps":[{"step":1,"weight":10,"status":"active","seconds":30}]
#
# Every phase is whole seconds and optional (absent = not measured). "build",
# "image_pull" and "rollout_wait" are parsed from the hook's log (docker
# build output, kubelet pull messages, the k8s templates' "N/M pods ready
# (Ns)" lines); they are part of "hook", not added to it.
#
# Public API:
#   _perf_run_begin                  new deploy run (run_id, preflight reset)
#   _perf_svc_begin SVC              start timing a service
#   _perf_attempt_begin              start a (re)try of the hook
#   _perf_start NAME / _perf_stop NAME   NAME: PREFLIGHT GIT HOOK HEALTH ROLLOUT
#   _perf_ro_step STEP WEIGHT STATUS rollout engine step boundary
#   _perf_scan_log FILE              parse build/cache/pull signals from a log
#   _perf_event_json                 the additive event fields (",..." or "")
#   _perf_phases_json                {"git_pull":3,...} or null
#   _perf_svc_end                    stop timing (events get no extra fields)
#   _perf_slow_notice SVC NAME SECS  dim "took 3m12s (median 1m40s)" line
#   _perf_median_for SVC [N]         median duration of recent ok deploys

_PERF_ON=false
_PERF_SVC=""
_PERF_RUN_ID=""
_PERF_PREFLIGHT_S=""
_PERF_PREFLIGHT_T0=""
_PERF_PREFLIGHT_USED=false
_PERF_EXIT=""
_PERF_FAILED_PHASE=""
_PERF_HEALTH_STATUS=""
_PERF_END=""
_PERF_ATTEMPT_T0=""
_PERF_GIT_S="" _PERF_HOOK_S="" _PERF_HEALTH_S="" _PERF_ROLLOUT_S=""
_PERF_GIT_T0="" _PERF_HOOK_T0="" _PERF_HEALTH_T0="" _PERF_ROLLOUT_T0=""
_PERF_BUILD_S="" _PERF_PULL_S="" _PERF_RWAIT_S=""
_PERF_C_STEPS="" _PERF_C_CACHED="" _PERF_C_CTX="" _PERF_C_BUILDKIT="" _PERF_C_SRC=""
_PERF_STEPS="" _PERF_STEP_T0="" _PERF_STEP_CUR=""

_perf_now() { date +%s; }

_perf_run_begin() {
  _PERF_RUN_ID="$(date +%Y%m%dT%H%M%S)-$$"
  _PERF_PREFLIGHT_S=""
  _PERF_PREFLIGHT_T0=""
  _PERF_PREFLIGHT_USED=false
}

_perf_reset_attempt() {
  _PERF_ATTEMPT_T0=$(_perf_now)
  _PERF_GIT_S="" _PERF_HOOK_S="" _PERF_HEALTH_S="" _PERF_ROLLOUT_S=""
  _PERF_GIT_T0="" _PERF_HOOK_T0="" _PERF_HEALTH_T0="" _PERF_ROLLOUT_T0=""
  _PERF_BUILD_S="" _PERF_PULL_S="" _PERF_RWAIT_S=""
  _PERF_C_STEPS="" _PERF_C_CACHED="" _PERF_C_CTX="" _PERF_C_BUILDKIT="" _PERF_C_SRC=""
  _PERF_STEPS="" _PERF_STEP_T0="" _PERF_STEP_CUR=""
  _PERF_EXIT="" _PERF_FAILED_PHASE="" _PERF_HEALTH_STATUS="" _PERF_END=""
}

_perf_svc_begin() {
  _PERF_ON=true
  _PERF_SVC="$1"
  _perf_reset_attempt
}

# A retry of the same service: phases describe the attempt that produced
# the event (menu/think time before a retry is not deploy time)
_perf_attempt_begin() {
  [[ "$_PERF_ON" == "true" ]] || return 0
  _perf_reset_attempt
}

_perf_svc_end() {
  _PERF_ON=false
  _PERF_SVC=""
}

# _perf_start NAME — NAME is one of PREFLIGHT GIT HOOK HEALTH ROLLOUT
_perf_start() {
  case "$1" in
    PREFLIGHT|GIT|HOOK|HEALTH|ROLLOUT) ;;
    *) return 0 ;;
  esac
  eval "_PERF_${1}_T0=\$(_perf_now)"
}

# _perf_stop NAME — adds the elapsed seconds since _perf_start NAME
_perf_stop() {
  case "$1" in
    PREFLIGHT|GIT|HOOK|HEALTH|ROLLOUT) ;;
    *) return 0 ;;
  esac
  local t0 prev now
  eval "t0=\${_PERF_${1}_T0:-}"
  [[ "$t0" =~ ^[0-9]+$ ]] || return 0
  eval "prev=\${_PERF_${1}_S:-0}"
  [[ "$prev" =~ ^[0-9]+$ ]] || prev=0
  now=$(_perf_now)
  eval "_PERF_${1}_S=$(( prev + now - t0 ))"
  eval "_PERF_${1}_T0=''"
}

# Rollout engine hook: called from _ro_ev_step at every step boundary.
# Closes the previous step (with its duration) and opens the new one.
_perf_ro_step() {
  [[ "$_PERF_ON" == "true" ]] || return 0
  local step="$1" weight="$2" status="$3" now
  [[ "$step" =~ ^[0-9]+$ && "$weight" =~ ^[0-9]+$ ]] || return 0
  now=$(_perf_now)
  _perf_ro_close "$now"
  _PERF_STEP_CUR="${step}|${weight}|${status}"
  _PERF_STEP_T0="$now"
}

_perf_ro_close() {
  [[ -n "$_PERF_STEP_CUR" && "$_PERF_STEP_T0" =~ ^[0-9]+$ ]] || return 0
  local s w st secs
  IFS='|' read -r s w st <<<"$_PERF_STEP_CUR"
  secs=$(( $1 - _PERF_STEP_T0 ))
  (( secs < 0 )) && secs=0
  [[ "$st" =~ ^[a-z_]+$ ]] || st="active"
  _PERF_STEPS="${_PERF_STEPS}${_PERF_STEPS:+,}{\"step\":${s},\"weight\":${w},\"status\":\"${st}\",\"seconds\":${secs}}"
  _PERF_STEP_CUR=""
  _PERF_STEP_T0=""
}

# Parse a hook log for build / cache / image pull signals. Sets
# _PERF_BUILD_S _PERF_PULL_S _PERF_RWAIT_S _PERF_C_STEPS _PERF_C_CACHED
# _PERF_C_CTX _PERF_C_BUILDKIT _PERF_C_SRC (empty when not found).
#   BuildKit (plain progress, what docker prints when not on a TTY):
#     "#5 [2/6] RUN npm ci"  step   "#5 CACHED"  cache hit
#     "#5 DONE 12.3s"        step duration (summed for build time)
#     "#3 transferring context: 2.34MB"  build context size
#   Legacy builder: "Step 3/9 : ...", " ---> Using cache",
#     "Sending build context to Docker daemon  123.4MB"
#   kubelet: 'Successfully pulled image "x" in 12.3s'
#   k8s templates: "2/3 pods ready (15s)"
_perf_scan_log() {
  local f="$1" out
  _PERF_BUILD_S="" _PERF_PULL_S="" _PERF_RWAIT_S=""
  _PERF_C_STEPS="" _PERF_C_CACHED="" _PERF_C_CTX="" _PERF_C_BUILDKIT="" _PERF_C_SRC=""
  [[ -f "$f" ]] || return 0
  out=$(awk '
    function unit(n, u) {
      u = toupper(u)
      if (u == "KB") return n * 1000
      if (u == "MB") return n * 1000000
      if (u == "GB") return n * 1000000000
      return n
    }
    /^#[0-9]+ \[[^]]*[0-9]+\/[0-9]+\]/ { id = $1; if (!(id in steps)) { steps[id] = 1; nsteps++ } bk = 1 }
    /^#[0-9]+ CACHED/ { id = $1; if (!(id in cached)) { cached[id] = 1; ncached++ } bk = 1 }
    /^#[0-9]+ DONE [0-9.]+s/ { id = $1; if (id in steps) { v = $3; sub(/s$/, "", v); done[id] = v + 0 } }
    /transferring context: [0-9.]+ ?[kKMG]?B/ {
      s = $0; sub(/.*transferring context: /, "", s)
      n = s; sub(/[^0-9.].*/, "", n); u = s; sub(/^[0-9.]+ ?/, "", u); sub(/[^A-Za-z].*/, "", u)
      b = unit(n + 0, u); if (b > ctx) ctx = b
    }
    /^Step [0-9]+\/[0-9]+ :/ { legacy_steps++ }
    /---> Using cache/ { legacy_cached++ }
    /Sending build context to Docker daemon/ {
      s = $0; sub(/.*Docker daemon[ \t]*/, "", s)
      n = s; sub(/[^0-9.].*/, "", n); u = s; sub(/^[0-9.]+ ?/, "", u); sub(/[^A-Za-z].*/, "", u)
      b = unit(n + 0, u); if (b > ctx) ctx = b
    }
    /Successfully pulled image .* in [0-9.]+(ms|s)/ {
      s = $0; sub(/.* in /, "", s); n = s; sub(/[^0-9.].*/, "", n)
      if (s ~ /^[0-9.]+ms/) n = n / 1000
      pull += n
    }
    /pods ready \([0-9]+s\)/ { s = $0; sub(/.*pods ready \(/, "", s); sub(/s\).*/, "", s); rwait = s + 0 }
    END {
      build = 0
      for (id in done) if (!(id in cached)) build += done[id]
      if (nsteps > 0) { st = nsteps; ca = ncached + 0; kit = "true" }
      else if (legacy_steps > 0) { st = legacy_steps; ca = legacy_cached + 0; kit = "false" }
      else { st = ""; ca = ""; kit = "" }
      printf "%s %s %s %s %s %s %s\n",
        (st != "" && build > 0 ? int(build + 0.5) : "-"), (st == "" ? "-" : st), (ca == "" ? "-" : ca),
        (ctx > 0 ? int(ctx) : "-"), (kit == "" ? "-" : kit),
        (pull > 0 ? int(pull + 0.5) : "-"), (rwait > 0 ? rwait : "-")
    }' "$f" 2>/dev/null) || return 0
  local b st ca cx kit pl rw
  read -r b st ca cx kit pl rw <<<"$out"
  [[ "$b" =~ ^[0-9]+$ ]] && { _PERF_BUILD_S="$b"; _PERF_C_SRC="log"; }
  [[ "$st" =~ ^[0-9]+$ ]] && _PERF_C_STEPS="$st"
  [[ "$ca" =~ ^[0-9]+$ ]] && _PERF_C_CACHED="$ca"
  [[ "$cx" =~ ^[0-9]+$ ]] && _PERF_C_CTX="$cx"
  [[ "$kit" == "true" || "$kit" == "false" ]] && _PERF_C_BUILDKIT="$kit"
  [[ "$pl" =~ ^[0-9]+$ ]] && _PERF_PULL_S="$pl"
  [[ "$rw" =~ ^[0-9]+$ ]] && _PERF_RWAIT_S="$rw"
  # A docker build happened but its time isn't separable (legacy builder):
  # count the whole hook as build time
  if [[ -z "$_PERF_BUILD_S" && -n "$_PERF_C_STEPS" && "${_PERF_HOOK_S:-}" =~ ^[0-9]+$ ]]; then
    _PERF_BUILD_S="$_PERF_HOOK_S"
    _PERF_C_SRC="hook"
  fi
  # Summed BuildKit step times can exceed wall time (parallel stages)
  if [[ -n "$_PERF_BUILD_S" && "${_PERF_HOOK_S:-}" =~ ^[0-9]+$ ]] && (( _PERF_BUILD_S > _PERF_HOOK_S )); then
    _PERF_BUILD_S="$_PERF_HOOK_S"
  fi
  return 0
}

# End of the timed attempt: frozen when its event is written (so a log
# viewer prompt or a menu afterwards isn't counted), else now
_perf_end() {
  if [[ "$_PERF_END" =~ ^[0-9]+$ ]]; then printf '%s' "$_PERF_END"; else _perf_now; fi
}

# Seconds the rollout engine has spent, minus the deploy hook it ran
_perf_rollout_secs() {
  local r="${_PERF_ROLLOUT_S:-}" now
  if [[ "$_PERF_ROLLOUT_T0" =~ ^[0-9]+$ ]]; then
    now=$(_perf_end)
    r=$(( ${r:-0} + now - _PERF_ROLLOUT_T0 - ${_PERF_HOOK_S:-0} ))
    (( r < 0 )) && r=0
  fi
  printf '%s' "$r"
}

# {"git_pull":3,"hook":70,...,"total":95} (or "null" when not timing)
_perf_phases_json() {
  [[ "$_PERF_ON" == "true" ]] || { printf 'null'; return 0; }
  local out="" total end
  end=$(_perf_end)
  total=$(( end - ${_PERF_ATTEMPT_T0:-$end} ))
  if [[ "$_PERF_PREFLIGHT_USED" != "true" && "$_PERF_PREFLIGHT_S" =~ ^[0-9]+$ ]]; then
    out="\"preflight\":${_PERF_PREFLIGHT_S}"
  fi
  local pair k v
  for pair in "git_pull:${_PERF_GIT_S:-}" "hook:${_PERF_HOOK_S:-}" "build:${_PERF_BUILD_S:-}" \
    "image_pull:${_PERF_PULL_S:-}" "rollout_wait:${_PERF_RWAIT_S:-}" "rollout:$(_perf_rollout_secs)" \
    "health:${_PERF_HEALTH_S:-}"; do
    k="${pair%%:*}" v="${pair#*:}"
    [[ "$v" =~ ^[0-9]+$ ]] || continue
    out="${out}${out:+,}\"${k}\":${v}"
  done
  out="${out}${out:+,}\"total\":${total}"
  printf '{%s}' "$out"
}

# {"steps":12,"cached":10,"ratio":0.83,...} or "" when no build was seen
_perf_cache_json() {
  local out=""
  if [[ "$_PERF_C_STEPS" =~ ^[0-9]+$ ]] && (( _PERF_C_STEPS > 0 )); then
    local ca="${_PERF_C_CACHED:-0}" ratio
    ratio=$(awk -v c="$ca" -v s="$_PERF_C_STEPS" 'BEGIN { printf "%.2f", c / s }')
    out="\"steps\":${_PERF_C_STEPS},\"cached\":${ca},\"ratio\":${ratio}"
  fi
  [[ "$_PERF_C_CTX" =~ ^[0-9]+$ ]] && out="${out}${out:+,}\"context_bytes\":${_PERF_C_CTX}"
  [[ -n "$_PERF_C_BUILDKIT" ]] && out="${out}${out:+,}\"buildkit\":${_PERF_C_BUILDKIT}"
  [[ -n "$_PERF_C_SRC" ]] && out="${out}${out:+,}\"build_source\":\"${_PERF_C_SRC}\""
  [[ -n "$out" ]] && printf '{%s}' "$out"
  return 0
}

# Additive fields for the deploy event being written (leading comma), or
# nothing when no service is being timed. The caller (_history_log_event)
# freezes _PERF_END first and marks preflight as used afterwards, so only
# the first service of a run carries it. Usage: _perf_event_json [status]
_perf_event_json() {
  [[ "$_PERF_ON" == "true" ]] || return 0
  local status="${1:-}" end
  end=$(_perf_end)
  _perf_ro_close "$end"
  local phases cache total out=""
  phases=$(_perf_phases_json)
  total=$(( end - ${_PERF_ATTEMPT_T0:-$end} ))
  [[ -n "$_PERF_RUN_ID" ]] && out="${out},\"run_id\":\"${_PERF_RUN_ID}\""
  out="${out},\"duration\":${total}"
  [[ "$_PERF_EXIT" =~ ^[0-9]+$ ]] && out="${out},\"exit_code\":${_PERF_EXIT}"
  [[ "$_PERF_HEALTH_STATUS" =~ ^(healthy|unhealthy|disabled)$ ]] && out="${out},\"health\":\"${_PERF_HEALTH_STATUS}\""
  if [[ "$status" == "failed" ]]; then
    local fp="$_PERF_FAILED_PHASE"
    if [[ -z "$fp" ]]; then
      if [[ "$_PERF_ROLLOUT_T0" =~ ^[0-9]+$ && ! "$_PERF_HOOK_T0" =~ ^[0-9]+$ ]]; then fp="rollout"; else fp="hook"; fi
    fi
    [[ "$fp" =~ ^[a-z_]+$ ]] && out="${out},\"failed_phase\":\"${fp}\""
  fi
  out="${out},\"phases\":${phases}"
  cache=$(_perf_cache_json)
  [[ -n "$cache" ]] && out="${out},\"cache\":${cache}"
  [[ -n "$_PERF_STEPS" ]] && out="${out},\"rollout_steps\":[${_PERF_STEPS}]"
  printf '%s' "$out"
}

# Median duration (seconds) of the last N (default 20) successful deploys
# of a service that recorded a duration, skipping the newest SKIP events
# (default 0). Prints nothing when fewer than 5 samples.
# Usage: _perf_median_for events_file svc [n] [skip]
_perf_median_for() {
  local events="$1" svc="$2" n="${3:-20}" skip="${4:-0}"
  [[ -f "$events" ]] && command -v jq >/dev/null 2>&1 || return 0
  grep -F "\"service\":$(_perf_jstr "$svc")" "$events" 2>/dev/null | grep -F '"action":"deploy"' \
    | grep -F '"status":"ok"' | grep -F '"duration":' \
    | jq -rs --argjson n "$n" --argjson skip "$skip" '
      [.[] | .duration | numbers] | .[0:(length - $skip)] | .[-$n:]
      | if length < 5 then empty else (sort | .[(length - 1) / 2 | floor]) end' 2>/dev/null
}

_perf_jstr() {
  if declare -F _json_str >/dev/null 2>&1; then _json_str "$1"; else printf '"%s"' "$1"; fi
}

# After a service deployed: one dim line when it was much slower than usual
# (>= 1.5x the median of earlier deploys and at least 20s more).
# Usage: _perf_slow_notice project_dir svc name seconds
_perf_slow_notice() {
  local dir="$1" svc="$2" name="$3" secs="$4" med
  [[ "$secs" =~ ^[0-9]+$ ]] || return 0
  med=$(_perf_median_for "${dir}/.muster/logs/deploy-events.log" "$svc" 20 1)
  [[ "$med" =~ ^[0-9]+$ ]] && (( med > 0 )) || return 0
  (( secs * 2 >= med * 3 && secs - med >= 20 )) || return 0
  printf '  %b%s took %s (median %s) — muster insights %s%b\n' "${DIM}" "$name" \
    "$(_perf_fmt "$secs")" "$(_perf_fmt "$med")" "$svc" "${RESET}"
}

# 41s / 2m05s / 1h 05m / 3d 4h
_perf_fmt() {
  local s="${1:-0}"
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  if (( s >= 172800 )); then
    printf '%dd %dh' $(( s / 86400 )) $(( (s % 86400) / 3600 ))
  elif (( s >= 3600 )); then
    printf '%dh %02dm' $(( s / 3600 )) $(( (s % 3600) / 60 ))
  elif (( s >= 60 )); then
    printf '%dm%02ds' $(( s / 60 )) $(( s % 60 ))
  else
    printf '%ds' "$s"
  fi
}
