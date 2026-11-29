#!/usr/bin/env bash
# muster/lib/core/nextstep.sh — the dashboard's single context-aware
# "Next step" line. Pure function of project state, so it's testable.
#
# _next_step PROJECT_DIR
#   Sets NEXT_STEP_TEXT   (what to show, "" when nothing to suggest)
#        NEXT_STEP_ACTION (dashboard action that Enter should run, may be "")
#        NEXT_STEP_KIND   (failure|rollout|approval|lock|env|first_deploy|perf|update|ok|"")
#        NEXT_STEP_SERVICE (service the step is about: rollout, perf; else "")
#        NEXT_STEP_CMD    (the CLI command it stands for, may be "")
#
# shellcheck disable=SC2034
# Priority: recent failure > paused rollout > hooks need approval >
#           stale lock > failing env check > no deploys yet >
#           deploys got much slower this week > update.

# "5m ago" for an epoch timestamp
_next_step_ago() {
  local then="$1" now diff
  now=$(date +%s)
  [[ "$then" =~ ^[0-9]+$ ]] || { printf 'recently'; return; }
  diff=$(( now - then ))
  (( diff < 0 )) && diff=0
  if (( diff < 60 )); then printf '%ss ago' "$diff"
  elif (( diff < 3600 )); then printf '%sm ago' $(( diff / 60 ))
  elif (( diff < 86400 )); then printf '%sh ago' $(( diff / 3600 ))
  else printf '%sd ago' $(( diff / 86400 ))
  fi
}

# Epoch seconds of the newest successful deploy of a service in the events
# log (echo 0 when none). Events use "YYYY-MM-DD HH:MM:SS" local time.
_next_step_last_ok() {
  local events="$1" svc="$2" ts
  [[ -f "$events" ]] || { printf '0'; return; }
  ts=$(grep -F "\"service\":\"${svc}\"" "$events" 2>/dev/null \
    | grep -F '"action":"deploy"' | grep -F '"status":"ok"' | tail -1 \
    | sed -nE 's/.*"ts":"([^"]+)".*/\1/p')
  [[ -z "$ts" ]] && { printf '0'; return; }
  local e
  e=$(date -j -f "%Y-%m-%d %H:%M:%S" "$ts" +%s 2>/dev/null \
    || date -d "$ts" +%s 2>/dev/null || echo 0)
  printf '%s' "$e"
}

# Returns 0 when a deploy of svc succeeded after the failure recorded in
# .muster/logs/.last_failure. seq is the line count of the events log when
# the failure was recorded (hints_record_failure): an ok deploy line after
# it fixed the failure, whatever the clock says. Records without seq (or a
# log that has since shrunk) fall back to timestamps, where a tie counts as
# not fixed. Usage: _next_step_failure_fixed events svc ts [seq]
_next_step_failure_fixed() {
  local events="$1" svc="$2" ts="$3" seq="${4:-}" lines
  [[ -f "$events" ]] || return 1
  if [[ "$seq" =~ ^[0-9]+$ ]]; then
    lines=$(awk 'END { print NR }' "$events" 2>/dev/null)
    if [[ "$lines" =~ ^[0-9]+$ ]] && (( lines >= seq )); then
      awk -v n="$seq" -v s="\"service\":\"${svc}\"" '
        NR > n && index($0, s) && index($0, "\"action\":\"deploy\"") && index($0, "\"status\":\"ok\"") { f = 1 }
        END { exit(f ? 0 : 1) }' "$events" 2>/dev/null
      return
    fi
  fi
  [[ "$ts" =~ ^[0-9]+$ ]] || return 1
  (( $(_next_step_last_ok "$events" "$svc") > ts ))
}

# A blue-green/canary rollout waiting for a human, from the local mirror
# the rollout engine keeps (.muster/logs/.rollouts/<svc>.json, see
# _ro_mirror). Mirrors older than 14 days are ignored. Sets
# NEXT_STEP_* and returns 0 when there is one.
_next_step_rollout() {
  local dir="$1" f now line
  now=$(date +%s)
  command -v jq >/dev/null 2>&1 || return 1
  for f in "${dir}/.muster/logs/.rollouts"/*.json; do
    [[ -f "$f" ]] || continue
    line=$(jq -r --argjson now "$now" '
      select((.state == "paused" or .state == "awaiting_promotion" or .state == "degraded")
             and ((.updated_epoch // 0) > ($now - 1209600)))
      | [.service, .state, (.strategy // ""), ((.weight // 0) | tostring), ((.next_weight // 100) | tostring),
         (.candidate_version // ""), (.stable_version // "")] | join("\u001f")' "$f" 2>/dev/null)
    [[ -z "$line" ]] && continue
    local svc st strat w nw cv sv
    IFS=$'\x1f' read -r svc st strat w nw cv sv <<<"$line"
    [[ "$svc" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || continue
    NEXT_STEP_SERVICE="$svc"
    NEXT_STEP_ACTION="Rollout: promote or abort"
    NEXT_STEP_KIND="rollout"
    case "$st" in
      degraded)
        NEXT_STEP_TEXT="${svc} ${strat} rollout is degraded at ${w}% — abort it (muster abort ${svc}) or promote (muster promote ${svc})"
        NEXT_STEP_CMD="muster abort ${svc}"
        ;;
      awaiting_promotion)
        NEXT_STEP_TEXT="${svc}${cv:+ ${cv}} is up on the preview — switch traffic (muster promote ${svc}) or abort (muster abort ${svc})"
        NEXT_STEP_CMD="muster promote ${svc}"
        ;;
      *)
        if [[ "$nw" == "100" ]]; then
          NEXT_STEP_TEXT="${svc} canary paused at ${w}% — promote ${svc} to 100% (muster promote ${svc}) or abort (muster abort ${svc})"
        else
          NEXT_STEP_TEXT="${svc} canary paused at ${w}% — promote ${svc} to ${nw}% (muster promote ${svc}) or abort (muster abort ${svc})"
        fi
        NEXT_STEP_CMD="muster promote ${svc}"
        ;;
    esac
    return 0
  done
  return 1
}

# A failing `muster env check` (no decryption; cached between refreshes)
_next_step_env() {
  local dir="$1" doc first code key _msg env fix n
  [[ -n "${MUSTER_ROOT:-}" ]] || return 1
  declare -F _env_check_json >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/env_check.sh" 2>/dev/null || return 1
  _env_check_present "$dir" || return 1
  doc=$(_env_check_json "$dir" "" --no-decrypt 2>/dev/null) || return 1
  n=$(printf '%s' "$doc" | jq -r '.errors | length' 2>/dev/null)
  [[ "$n" =~ ^[0-9]+$ ]] && (( n > 0 )) || return 1
  env=$(printf '%s' "$doc" | jq -r '.env // "local"')
  first=$(printf '%s' "$doc" | jq -r '.errors[0] | [.code, (.key // ""), .message] | join("\u001f")')
  IFS=$'\x1f' read -r code key _msg <<<"$first"
  fix=$(_env_check_fix "$code" "$key" "$env")
  local more=""
  (( n > 1 )) && more=" (+$(( n - 1 )) more)"
  NEXT_STEP_TEXT="env check failed for ${env}: ${_msg}${more}"
  [[ -n "$fix" ]] && NEXT_STEP_TEXT="${NEXT_STEP_TEXT} — ${fix}"
  NEXT_STEP_ACTION="Fix env"
  NEXT_STEP_KIND="env"
  NEXT_STEP_CMD="${fix:-muster env check --env ${env}}"
  return 0
}

_next_step() {
  local dir="$1"
  NEXT_STEP_TEXT="" NEXT_STEP_ACTION="" NEXT_STEP_KIND="" NEXT_STEP_SERVICE="" NEXT_STEP_CMD=""
  local logs="${dir}/.muster/logs"
  local events="${logs}/deploy-events.log"

  # 1. A failure that hasn't been fixed by a later successful deploy
  local lf="${logs}/.last_failure"
  if [[ -f "$lf" ]]; then
    local ts svc action _rc _log _hid seq _rest
    IFS='|' read -r ts svc action _rc _log _hid seq _rest < "$lf"
    if [[ "$ts" =~ ^[0-9]+$ && -n "$svc" ]]; then
      local age=$(( $(date +%s) - ts ))
      if (( age < 86400 )) && ! _next_step_failure_fixed "$events" "$svc" "$ts" "$seq"; then
        local what="failed"
        [[ "$action" == "rollback" ]] && what="rollback failed"
        [[ "$action" == "health" ]] && what="failed its health check"
        NEXT_STEP_TEXT="${svc} ${what} $(_next_step_ago "$ts") — press Enter to see why"
        NEXT_STEP_ACTION="Explain last failure"
        NEXT_STEP_KIND="failure"
        NEXT_STEP_CMD="muster explain"
        return 0
      fi
    fi
  fi

  # 2. A blue-green/canary rollout waiting for promote or abort
  _next_step_rollout "$dir" && return 0

  # 3. Hooks that need approval on this machine
  local _hs=""
  declare -F global_config_get >/dev/null 2>&1 && _hs=$(global_config_get "hook_security" 2>/dev/null || true)
  if declare -F _hook_trust_pending >/dev/null 2>&1 && [[ "$_hs" != "off" ]]; then
    local svcs=() s
    for s in "${dir}/.muster/hooks"/*/; do
      [[ -d "$s" ]] || continue
      s="${s%/}"
      svcs[${#svcs[@]}]="${s##*/}"
    done
    if (( ${#svcs[@]} > 0 )) && _hook_trust_pending "$dir" "${svcs[@]}" 2>/dev/null; then
      local n=${#_HOOK_PENDING[@]}
      NEXT_STEP_TEXT="${n} hook$( (( n != 1 )) && echo s) need$( (( n == 1 )) && echo s) approval before deploying — press Enter to review"
      NEXT_STEP_ACTION="Approve hooks"
      NEXT_STEP_KIND="approval"
      NEXT_STEP_CMD="muster hooks approve"
      return 0
    fi
  fi

  # 4. A deploy lock whose process is gone
  local lock="${dir}/.muster/deploy.lock"
  if [[ -f "$lock" ]]; then
    local pid
    pid=$(sed -nE 's/.*"pid"[[:space:]]*:[[:space:]]*"?([0-9]+).*/\1/p' "$lock" 2>/dev/null | head -1)
    if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
      NEXT_STEP_TEXT="A crashed deploy left its lock behind — press Enter to clear it"
      NEXT_STEP_ACTION="Doctor --fix"
      NEXT_STEP_KIND="lock"
      NEXT_STEP_CMD="muster doctor --fix"
      return 0
    fi
  fi

  # 5. muster env check fails (missing/invalid keys, plaintext secrets)
  _next_step_env "$dir" && return 0

  # 6. Never deployed
  if [[ ! -s "$events" ]] || ! grep -q '"action":"deploy"' "$events" 2>/dev/null; then
    NEXT_STEP_TEXT="No deploys yet — press Enter to deploy"
    NEXT_STEP_ACTION="Deploy"
    NEXT_STEP_KIND="first_deploy"
    NEXT_STEP_CMD="muster deploy"
    return 0
  fi

  # 7. A service's deploys got >= 30% slower this week (lib/core/insights.sh)
  if [[ -n "${MUSTER_ROOT:-}" ]] && { declare -F _insights_trend_alert >/dev/null 2>&1 \
      || source "$MUSTER_ROOT/lib/core/insights.sh" 2>/dev/null; } && _insights_trend_alert "$dir"; then
    NEXT_STEP_TEXT="Deploys of ${INSIGHTS_ALERT_SVC} got ${INSIGHTS_ALERT_PCT}% slower this week — see muster insights ${INSIGHTS_ALERT_SVC}"
    NEXT_STEP_ACTION="Insights"
    NEXT_STEP_KIND="perf"
    NEXT_STEP_SERVICE="$INSIGHTS_ALERT_SVC"
    NEXT_STEP_CMD="muster insights ${INSIGHTS_ALERT_SVC}"
    return 0
  fi

  # 8. Update available
  if [[ "${MUSTER_UPDATE_AVAILABLE:-false}" == "true" ]]; then
    local v=""
    [[ -n "${_MUSTER_LATEST_TAG:-}" ]] && v=" (${_MUSTER_LATEST_TAG})"
    NEXT_STEP_TEXT="Update available${v} — press Enter to update"
    NEXT_STEP_ACTION="Update muster"
    NEXT_STEP_KIND="update"
    return 0
  fi

  NEXT_STEP_KIND="ok"
  return 0
}
