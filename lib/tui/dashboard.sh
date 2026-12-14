#!/usr/bin/env bash
# muster/lib/tui/dashboard.sh — Live status dashboard

source "$MUSTER_ROOT/lib/tui/menu.sh"
source "$MUSTER_ROOT/lib/tui/spinner.sh"
source "$MUSTER_ROOT/lib/core/updater.sh"
source "$MUSTER_ROOT/lib/core/build_context.sh"
source "$MUSTER_ROOT/lib/core/just_runner.sh"
source "$MUSTER_ROOT/lib/core/nextstep.sh"
source "$MUSTER_ROOT/lib/core/hook_security.sh"

# Each project gets its own cache. Two unrelated projects often both have
# services called "api" and "web". Never show the other project's result.
_dashboard_cache_dir() {
  local root id
  root=$(cd -- "$1" && pwd -P) || return 1
  id=$(printf '%s' "$root" | cksum | awk '{print $1 "-" $2}') || return 1
  [[ -n "$id" ]] || return 1
  printf '%s/.muster/health_cache/%s' "$HOME" "$id"
}

# Both the full-screen and minimal views check the actual script/recipe and
# use the hook runner's project directory and timeout. Keep remote commands
# on demand: a refresh should never run a remote hook on this computer.
_dashboard_health_state() (
  local svc="$1" project_dir="$2" timeout="$3"
  local hd="$project_dir/.muster/hooks/$svc" hook enabled use_just=false
  _hook_validate_service_key "$svc" || { echo blocked; return; }
  enabled=$(config_get ".services.${svc}.health.enabled")
  if [[ "$enabled" == false ]]; then echo disabled; return; fi
  if [[ "$(config_get ".services.${svc}.remote.enabled")" == true ]]; then
    echo remote; return
  fi
  hook="$hd/health.sh"
  if _just_available "$hd"; then
    _hook_security_check "$hd/justfile" "$project_dir" silent >/dev/null 2>&1 || { echo blocked; return; }
    if _just_has_recipe "$hd" health; then use_just=true; fi
  fi
  if [[ "$use_just" == false ]]; then
    [[ -x "$hook" ]] || { echo disabled; return; }
    _hook_security_check "$hook" "$project_dir" silent >/dev/null 2>&1 || { echo blocked; return; }
  fi
  local key value
  while IFS='=' read -r key value; do
    [[ -n "$key" ]] && export "$key=$value"
  done < <(k8s_env_for_service "$svc")
  if [[ "$use_just" == true ]]; then
    _run_with_timeout "$timeout" just --justfile "$hd/justfile" health &>/dev/null
  else
    _run_hook_with_timeout "$timeout" "$hook" &>/dev/null
  fi && echo healthy || echo unhealthy
)

_dashboard_timeout() {
  local timeout
  timeout=$(global_config_get "default_health_timeout" 2>/dev/null || true)
  [[ "$timeout" =~ ^[1-9][0-9]*$ ]] || timeout=10
  printf '%s' "$timeout"
}

# Plain status for --minimal. Never depend on the background dashboard cache.
_dashboard_minimal_status() {
  local project_dir timeout svc name state
  project_dir="$(dirname "$CONFIG_FILE")"
  timeout=$(_dashboard_timeout)
  echo "muster: $(config_get '.project')"
  local total=0 healthy=0 unhealthy=0 disabled=0 blocked=0 remote=0 extra=""
  while IFS= read -r svc; do
    [[ -z "$svc" ]] && continue
    total=$((total + 1))
    name=$(config_get ".services.${svc}.name")
    [[ -z "$name" || "$name" == null ]] && name="$svc"
    state=$(_dashboard_health_state "$svc" "$project_dir" "$timeout")
    case "$state" in
      healthy) healthy=$((healthy + 1)) ;;
      unhealthy) unhealthy=$((unhealthy + 1)) ;;
      disabled) disabled=$((disabled + 1)) ;;
      remote) remote=$((remote + 1)); state="remote (run muster status)" ;;
      *) blocked=$((blocked + 1)); state="unknown (health hook blocked by security check)" ;;
    esac
    echo "  ${name}: ${state}"
  done < <(config_services)
  (( blocked > 0 )) && extra=", $blocked blocked"
  (( remote > 0 )) && extra="$extra, $remote remote"
  echo "muster: $total services ($healthy healthy, $unhealthy unhealthy, $disabled disabled$extra)"
}

# ── Shared header bar ──
# Brand on the left, version on the right when there is room.
# Usage: _dashboard_bar "left text" "right text"
_dashboard_bar() {
  local left="$1" right="${2:-}"
  local bar_w=$(( TERM_COLS - 2 ))
  (( bar_w > 100 )) && bar_w=100
  (( bar_w < 20 )) && bar_w=20
  local text="  ${left}"
  local text_len=${#text}
  # Narrow terminal: drop the right-hand text rather than wrap
  (( text_len + ${#right} + 1 > bar_w )) && right=""
  (( text_len > bar_w )) && { text="${text:0:$(( bar_w - 1 ))}"; text_len=${#text}; }
  local right_len=${#right}
  local pad_len=$(( bar_w - text_len - right_len ))
  (( pad_len < 1 )) && pad_len=1
  local pad
  printf -v pad '%*s' "$pad_len" ""
  if [[ -n "$BOLD" ]]; then
    printf ' %b%b%s%b%s%b%s%b\n' "$BOLD" "$ACCENT_BRIGHT" "$text" "$RESET" "$pad" "$DIM" "$right" "$RESET"
  else
    printf ' %s%s%s\n' "$text" "$pad" "$right"
  fi
}

# ── Thin separator ──
_dashboard_rule() {
  local rule_w=$(( TERM_COLS - 4 ))
  (( rule_w > 72 )) && rule_w=72
  (( rule_w < 10 )) && rule_w=10
  local rule
  printf -v rule '%*s' "$rule_w" ""
  if [[ "${MUSTER_ASCII:-}" == 1 ]]; then
    rule="${rule// /-}"
  else
    rule="${rule// /─}"
  fi
  printf '  %b%s%b\n' "${GRAY}" "$rule" "${RESET}"
}

_dashboard_pause() {
  echo ""
  printf '  %bPress any key to continue...%b' "$DIM" "$RESET"
  IFS= read -rsn1 -t 60 || true
  echo ""
}

_dashboard_print_svc_line() {
  local status_icon="$1" status_color="$2" display_name="$3" status_label="$4" cred_warn="$5" max_w="$6" lock_info="${7:-}"

  local available=$(( max_w - ${#status_label} - ${#lock_info} - ${#cred_warn} - 9 ))
  if (( available < 5 )); then
    lock_info=""
    available=$(( max_w - ${#status_label} - ${#cred_warn} - 7 ))
  fi
  (( available < 5 )) && available=5
  if (( ${#display_name} > available )); then
    display_name="${display_name:0:$((available - 3))}..."
  fi
  local left="  ${display_name}"
  local right="${status_label}"
  if [[ -n "$lock_info" ]]; then
    right="${lock_info} ${status_label}"
  fi
  if [[ -n "$cred_warn" ]]; then
    right="${cred_warn}  ${right}"
  fi

  local left_len=${#left}
  local right_len=${#right}
  local pad_len=$(( max_w - left_len - right_len - 4 ))
  (( pad_len < 1 )) && pad_len=1
  local pad
  printf -v pad '%*s' "$pad_len" ""

  if [[ -n "$cred_warn" && -n "$lock_info" ]]; then
    printf '  %b%s%b %s%s%b%s%b  %b%s%b %b%s%b\n' \
      "$status_color" "$status_icon" "${RESET}" "$display_name" "$pad" "${YELLOW}" "$cred_warn" "${RESET}" "${YELLOW}" "$lock_info" "${RESET}" "${DIM}" "$status_label" "${RESET}"
  elif [[ -n "$lock_info" ]]; then
    printf '  %b%s%b %s%s%b%s%b %b%s%b\n' \
      "$status_color" "$status_icon" "${RESET}" "$display_name" "$pad" "${YELLOW}" "$lock_info" "${RESET}" "${DIM}" "$status_label" "${RESET}"
  elif [[ -n "$cred_warn" ]]; then
    printf '  %b%s%b %s%s%b%s%b  %b%s%b\n' \
      "$status_color" "$status_icon" "${RESET}" "$display_name" "$pad" "${YELLOW}" "$cred_warn" "${RESET}" "${DIM}" "$status_label" "${RESET}"
  else
    printf '  %b%s%b %s%s%b%s%b\n' \
      "$status_color" "$status_icon" "${RESET}" "$display_name" "$pad" "${DIM}" "$status_label" "${RESET}"
  fi
}

_dashboard_header() {
  load_config

  local project
  project=$(config_get '.project')

  muster_tui_fullscreen
  clear

  # Branded header bar
  local _right="v${MUSTER_VERSION}  ${MUSTER_OS} ${MUSTER_ARCH}  "
  echo ""
  _dashboard_bar "muster  /  $project" "$_right"
  echo ""

  local services
  services=$(config_services)

  local w=$(( TERM_COLS - 4 ))
  (( w > 72 )) && w=72
  (( w < 10 )) && w=10

  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"

  # Gather active service locks (also cleans stale locks)
  local _svc_locks=""
  _svc_locks=$(_service_lock_list "$project_dir" 2>/dev/null)

  # Keep health results isolated from other projects using the same names.
  local cache timeout svc
  cache=$(_dashboard_cache_dir "$project_dir") || return 1
  mkdir -p "$cache" || return 1
  timeout=$(_dashboard_timeout)
  local _svc_keys=()
  while IFS= read -r svc; do
    [[ -z "$svc" ]] && continue
    _svc_keys[${#_svc_keys[@]}]="$svc"
    _hook_validate_service_key "$svc" || continue
    (
      local state
      state=$(_dashboard_health_state "$svc" "$project_dir" "$timeout")
      printf '%s' "${state:-blocked}" > "$cache/service-$svc"
    ) &
  done <<< "$services"

  # Check if a fleet deploy is in progress
  local _fleet_deploying="" _fleet_deploy_source=""
  if [[ -f "${project_dir}/.muster/.fleet_deploying" ]]; then
    _fleet_deploying="true"
    _fleet_deploy_source=$(cat "${project_dir}/.muster/.fleet_deploying" 2>/dev/null)
  fi

  # Check for pending fleet trust requests
  local _trust_pending_count=0
  if [[ -f "$HOME/.muster/fleet/pending.json" ]] && has_cmd jq; then
    _trust_pending_count=$(jq 'length' "$HOME/.muster/fleet/pending.json" 2>/dev/null)
    [[ -z "$_trust_pending_count" || "$_trust_pending_count" == "null" ]] && _trust_pending_count=0
  fi

  # Section header
  printf '  %bServices%b  %b%d%b' "$BOLD" "$RESET" "$DIM" "${#_svc_keys[@]}" "$RESET"
  if [[ "$_fleet_deploying" == "true" ]]; then
    printf '  %b⟳ deploying via %s%b' "${YELLOW}" "${_fleet_deploy_source:-remote}" "${RESET}"
  fi
  printf '\n'

  if (( _trust_pending_count > 0 )); then
    printf '  %b⚠ %d trust request%s pending%b\n' \
      "${YELLOW}" "$_trust_pending_count" \
      "$([ "$_trust_pending_count" != "1" ] && echo "s")" "${RESET}"
  fi

  # Render each service from cached health status
  local _idx=0
  while (( _idx < ${#_svc_keys[@]} )); do
    local svc="${_svc_keys[$_idx]}"

    # Read from persistent cache
    local status_icon status_color status_label
    if [[ "$_fleet_deploying" == "true" ]]; then
      # Fleet deploy in progress — show deploying status
      status_icon="◆"; status_color="$YELLOW"; status_label="deploying"
    elif ! _hook_validate_service_key "$svc"; then
      status_icon="!"; status_color="$YELLOW"; status_label="invalid name"
    elif [[ -f "$cache/service-$svc" ]]; then
      local _result
      _result=$(cat "$cache/service-$svc")
      case "$_result" in
        healthy)   status_icon="●"; status_color="$GREEN";  status_label="healthy" ;;
        unhealthy) status_icon="${SYM_ERR:-x}"; status_color="$RED";    status_label="unhealthy" ;;
        blocked)   status_icon="!"; status_color="$YELLOW"; status_label="review hooks" ;;
        remote)    status_icon="○"; status_color="$GRAY";   status_label="remote · use status" ;;
        disabled)  status_icon="○"; status_color="$GRAY";   status_label="disabled" ;;
        *)         status_icon="○"; status_color="$YELLOW"; status_label="loading" ;;
      esac
    else
      status_icon="○"
      status_color="$YELLOW"
      status_label="loading"
    fi

    # Blue-green/canary in flight: show it next to the health word
    local _ro_mirror="${project_dir}/.muster/logs/.rollouts/${svc}.json"
    if [[ -f "$_ro_mirror" ]] && has_cmd jq; then
      local _ro_badge
      _ro_badge=$(jq -r '
        if .state == "paused" then "\(.strategy) \(.weight // 0)% paused"
        elif .state == "awaiting_promotion" then "\(.strategy) awaiting promote"
        elif .state == "degraded" then "\(.strategy) degraded"
        elif (.state // "") != "" and .state != "idle" and .state != "completed" then "\(.strategy) \(.state)"
        else empty end' "$_ro_mirror" 2>/dev/null)
      if [[ -n "$_ro_badge" ]]; then
        status_label="${_ro_badge} · ${status_label}"
        status_color="$YELLOW"
      fi
    fi

    # Format service line
    local name
    name=$(config_get ".services.${svc}.name")
    [[ -z "$name" || "$name" == null ]] && name="$svc"
    local cred_enabled
    cred_enabled=$(config_get ".services.${svc}.credentials.enabled")

    local cred_warn=""
    if [[ "$cred_enabled" == "true" ]]; then
      cred_warn="KEY"
    fi

    # Check for active service lock
    local _lock_indicator=""
    if [[ -n "$_svc_locks" ]]; then
      local _lock_line=""
      _lock_line=$(printf '%s\n' "$_svc_locks" | grep "^${svc}|" | head -1)
      if [[ -n "$_lock_line" ]]; then
        local _lock_user _lock_source
        _lock_user=$(printf '%s' "$_lock_line" | cut -d'|' -f2)
        _lock_source=$(printf '%s' "$_lock_line" | cut -d'|' -f3)
        if [[ "$_lock_source" == "local" ]]; then
          _lock_indicator="[locked by ${_lock_user}]"
        else
          _lock_indicator="[locked by ${_lock_source}]"
        fi
        # Truncate if too long for TUI width
        local _max_lock_len=$(( w - ${#name} - ${#status_label} - ${#cred_warn} - 10 ))
        (( _max_lock_len < 8 )) && _max_lock_len=8
        if (( ${#_lock_indicator} > _max_lock_len )); then
          _lock_indicator="${_lock_indicator:0:$((_max_lock_len - 2))}..]"
        fi
      fi
    fi

    if [[ "${MUSTER_ASCII:-}" == 1 ]]; then
      case "$status_icon" in
        ●) status_icon="*" ;;
        ○) status_icon="-" ;;
        ◆) status_icon=">" ;;
      esac
    fi
    _dashboard_print_svc_line "$status_icon" "$status_color" "$name" "$status_label" "$cred_warn" "$w" "$_lock_indicator"

    _idx=$((_idx + 1))
  done

  _dashboard_rule
  echo ""

  # Fleet panel (remotes.json or fleet dirs)
  local _fleet_config="${project_dir}/remotes.json"
  local _has_fleet=false
  [[ -f "$_fleet_config" ]] && _has_fleet=true
  fleet_cfg_has_any 2>/dev/null && _has_fleet=true

  if [[ "$_has_fleet" == "true" ]] && has_cmd jq; then
    printf '  %bFleet%b\n' "$BOLD" "$RESET"

    # Use the same transport selection as muster fleet test.
    declare -F fleet_check >/dev/null || source "$MUSTER_ROOT/lib/core/fleet.sh"
    # Local to this project, read by fleet_load_config and its helpers.
    # shellcheck disable=SC2034
    local FLEET_CONFIG_FILE=""
    fleet_load_config >/dev/null 2>&1 || true
    # Collect machines from fleet dirs or legacy
    local _fleet_machines=""
    _fleet_machines=$(fleet_machines 2>/dev/null)

    if [[ -z "$_fleet_machines" ]]; then
      printf '  %bNo servers configured%b\n' "${DIM}" "${RESET}"
    else
      # Launch background connection checks
      local _fleet_cache_dir="$cache/fleet"
      mkdir -p "$_fleet_cache_dir"
      local _fleet_keys=()

      while IFS= read -r _fm; do
        _hook_validate_service_key "$_fm" || continue
        _fleet_keys[${#_fleet_keys[@]}]="$_fm"

        (
          if fleet_check "$_fm" </dev/null >/dev/null 2>&1; then
            printf 'online' > "${_fleet_cache_dir}/${_fm}"
          else
            printf 'offline' > "${_fleet_cache_dir}/${_fm}"
          fi
        ) &
      done <<< "$_fleet_machines"

      # Render machines from cache
      local _fi=0
      while (( _fi < ${#_fleet_keys[@]} )); do
        local _fm="${_fleet_keys[$_fi]}"
        _fleet_load_machine "$_fm" 2>/dev/null || true
        local _fm_host="${_FM_USER}@${_FM_HOST}"
        [[ "$_FM_TRANSPORT" == cloud ]] && _fm_host="Fleet Cloud"
        local _fm_mode="${_FM_MODE}"

        local _fm_status_icon="○" _fm_status_color="$YELLOW" _fm_status_label="checking"
        if [[ -f "${_fleet_cache_dir}/${_fm}" ]]; then
          local _fm_cached
          _fm_cached=$(cat "${_fleet_cache_dir}/${_fm}")
          case "$_fm_cached" in
            online)  _fm_status_icon="●"; _fm_status_color="$GREEN"; _fm_status_label="online" ;;
            offline) _fm_status_icon="●"; _fm_status_color="$RED";   _fm_status_label="offline" ;;
          esac
        fi

        local _fm_display="${_fm}: ${_fm_host} (${_fm_mode})"
        _dashboard_print_svc_line "$_fm_status_icon" "$_fm_status_color" "$_fm_display" "$_fm_status_label" "" "$w"

        _fi=$(( _fi + 1 ))
      done
    fi

    _dashboard_rule
    echo ""
  fi
}

_dashboard_home() {
  set +u
  source "$MUSTER_ROOT/lib/core/registry.sh"
  source "$MUSTER_ROOT/lib/core/groups.sh"
  source "$MUSTER_ROOT/lib/commands/group.sh"

  # Kick off background update check (non-blocking)
  update_check_start

  while true; do
    muster_tui_fullscreen
    clear

    # Branded header bar
    local _right="v${MUSTER_VERSION}  ${MUSTER_OS} ${MUSTER_ARCH}  "
    echo ""
    _dashboard_bar "muster" "$_right"
    echo ""

    # Collect background update check result
    update_check_collect
    if [[ "$MUSTER_UPDATE_AVAILABLE" == "true" ]]; then
      local _banner_ver=""
      [[ -n "$_MUSTER_LATEST_TAG" ]] && _banner_ver=" (${_MUSTER_LATEST_TAG})"
      printf '  %b!%b %bUpdate available%s — run muster update%b\n' "${YELLOW}" "${RESET}" "${DIM}" "$_banner_ver" "${RESET}"
      echo ""
    fi

    # Load registered projects
    _registry_ensure_file
    local _project_names=()
    local _project_paths=()
    local _count=0

    if has_cmd jq; then
      _count=$(jq '.projects | length' "$MUSTER_PROJECTS_FILE" 2>/dev/null)
      [[ -z "$_count" ]] && _count=0

      local _i=0
      while (( _i < _count )); do
        local _pname _ppath
        _pname=$(jq -r ".projects[$_i].name" "$MUSTER_PROJECTS_FILE")
        _ppath=$(jq -r ".projects[$_i].path" "$MUSTER_PROJECTS_FILE")
        _project_names[${#_project_names[@]}]="$_pname"
        _project_paths[${#_project_paths[@]}]="$_ppath"
        _i=$(( _i + 1 ))
      done
    fi

    local actions=()

    local w=$(( TERM_COLS - 4 ))
    (( w > 72 )) && w=72
    (( w < 10 )) && w=10

    # Load groups and collect grouped project paths
    local _group_keys=()
    local _group_displays=()
    local _gcount=0
    local _grouped_paths=""

    # Use groups_list() which works with both fleet dirs and legacy groups.json
    while IFS= read -r _gkey; do
      [[ -z "$_gkey" ]] && continue
      _group_keys[${#_group_keys[@]}]="$_gkey"
      _group_displays[${#_group_displays[@]}]="$_gkey"
      _gcount=$(( _gcount + 1 ))

      # Collect local project paths from this group
      local _gpcount
      _gpcount=$(groups_project_count "$_gkey" 2>/dev/null)
      [[ -z "$_gpcount" ]] && _gpcount=0
      local _gpi=0
      while (( _gpi < _gpcount )); do
        local _gp_desc
        _gp_desc=$(groups_project_desc "$_gkey" "$_gpi" 2>/dev/null)
        # Only local transports have plain paths without @
        if [[ -n "$_gp_desc" && "$_gp_desc" != *"@"* && "$_gp_desc" != *"(cloud)"* ]]; then
          _grouped_paths="${_grouped_paths}|${_gp_desc}|"
        fi
        _gpi=$(( _gpi + 1 ))
      done
    done < <(groups_list 2>/dev/null)

    # ── Fleets section ──
    if (( _gcount > 0 )); then
      printf '  %b%bFleets%b\n' "${BOLD}" "${WHITE}" "${RESET}"

      local _gi=0
      while (( _gi < _gcount )); do
        local _gdisplay="${_group_displays[$_gi]}"
        local _gkey="${_group_keys[$_gi]}"
        local _gpcount
        _gpcount=$(groups_project_count "$_gkey" 2>/dev/null)
        [[ -z "$_gpcount" ]] && _gpcount=0

        local _right_text
        _right_text="${_gpcount} project$([ "$_gpcount" != "1" ] && echo "s")"
        local _left_len=$(( ${#_gdisplay} + 4 ))
        local _right_len=${#_right_text}
        local _pad_len=$(( w - _left_len - _right_len - 2 ))
        (( _pad_len < 1 )) && _pad_len=1
        local _pad
        printf -v _pad '%*s' "$_pad_len" ""

        printf '  %b○%b %b%s%b %s%b%s%b\n' \
          "${ACCENT}" "${RESET}" \
          "${WHITE}" "$_gdisplay" "${RESET}" \
          "$_pad" "${DIM}" "$_right_text" "${RESET}"

        actions[${#actions[@]}]="Fleet: ${_gdisplay}"
        _gi=$(( _gi + 1 ))
      done

      _dashboard_rule
      echo ""
    fi

    # ── Ungrouped projects section ──
    local _ungrouped_names=()
    local _ungrouped_paths=()
    local _ungrouped_count=0

    local _pi=0
    while (( _pi < _count )); do
      local _ppath="${_project_paths[$_pi]}"
      if [[ "$_grouped_paths" != *"|${_ppath}|"* ]]; then
        _ungrouped_names[${#_ungrouped_names[@]}]="${_project_names[$_pi]}"
        _ungrouped_paths[${#_ungrouped_paths[@]}]="$_ppath"
        _ungrouped_count=$(( _ungrouped_count + 1 ))
      fi
      _pi=$(( _pi + 1 ))
    done

    if (( _ungrouped_count > 0 )); then
      printf '  %b%bProjects%b\n' "${BOLD}" "${WHITE}" "${RESET}"

      local _ui=0
      while (( _ui < _ungrouped_count )); do
        local _display_path="${_ungrouped_paths[$_ui]}"
        _display_path="${_display_path/#$HOME/~}"
        local _pname="${_ungrouped_names[$_ui]}"

        # Truncate path to fit
        local max_path=$(( w - ${#_pname} - 6 ))
        (( max_path < 5 )) && max_path=5
        if (( ${#_display_path} > max_path )); then
          _display_path="...${_display_path: -$((max_path - 3))}"
        fi

        local content_len=$(( 4 + ${#_pname} + 1 + ${#_display_path} ))
        local pad_len=$(( w - content_len ))
        (( pad_len < 0 )) && pad_len=0
        local pad
        printf -v pad '%*s' "$pad_len" ""

        printf '  %b●%b %b%s%b %b%s%b%s\n' \
          "${GREEN}" "${RESET}" \
          "${WHITE}" "$_pname" "${RESET}" \
          "${DIM}" "$_display_path" "${RESET}" \
          "$pad"

        actions[${#actions[@]}]="${_pname}"
        _ui=$(( _ui + 1 ))
      done

      _dashboard_rule
    elif (( _gcount == 0 )); then
      printf '  %bStart here%b\n' "$BOLD" "$RESET"
      printf '  Try the sample or preview this folder before setup.\n'
      printf '  %bDocs  docs.getmuster.dev    Help  muster contribute%b\n' "$DIM" "$RESET"
      actions[${#actions[@]}]="Try a sample deploy"
      actions[${#actions[@]}]="Preview this folder"
    fi

    echo ""
    # If we're in a project directory, offer quick access
    local _cwd_project="" _cwd_project_name=""
    if find_config &>/dev/null; then
      _cwd_project=$(find_config)
      if has_cmd jq; then
        _cwd_project_name=$(jq -r '.project // "project"' "$_cwd_project" 2>/dev/null)
      else
        _cwd_project_name="project"
      fi
      actions[${#actions[@]}]="Current: ${_cwd_project_name}"
    fi
    actions[${#actions[@]}]="Setup new project"
    actions[${#actions[@]}]="Settings"
    if [[ "$MUSTER_UPDATE_AVAILABLE" == "true" ]]; then
      actions[${#actions[@]}]="Update muster"
    fi
    actions[${#actions[@]}]="Quit"

    menu_select "Actions" "${actions[@]}"

    case "$MENU_RESULT" in
      "Update muster")
        update_apply
        ;;
      Current:\ *)
        cmd_dashboard
        return 0
        ;;
      "Try a sample deploy")
        source "$MUSTER_ROOT/lib/commands/demo.sh"
        cmd_demo
        _dashboard_pause
        ;;
      "Preview this folder")
        ( source "$MUSTER_ROOT/lib/commands/setup.sh"; cmd_setup --scan --dry-run )
        _dashboard_pause
        ;;
      "Setup new project")
        source "$MUSTER_ROOT/lib/commands/setup.sh"
        cmd_setup || true
        # shellcheck disable=SC2034
        MUSTER_REDRAW_FN=""
        # After setup, check if we now have a config and switch to dashboard
        if find_config &>/dev/null; then
          cmd_dashboard
          return 0
        fi
        continue
        ;;
      "Settings")
        source "$MUSTER_ROOT/lib/commands/settings.sh"
        cmd_settings
        ;;
      "Quit")
        echo ""
        exit 0
        ;;
      Fleet:\ *)
        # Fleet selection — open group detail menu
        local _selected_fleet="${MENU_RESULT#Fleet: }"
        local _gsi=0
        while (( _gsi < ${#_group_keys[@]} )); do
          if [[ "$_selected_fleet" == "${_group_displays[$_gsi]}" ]]; then
            _group_detail_menu "${_group_keys[$_gsi]}"
            break
          fi
          _gsi=$(( _gsi + 1 ))
        done
        ;;
      __back__)
        # q quits; ESC is a no-op on the home screen, just redraw
        if [[ "${MENU_KEY:-}" == "q" ]]; then
          echo ""
          exit 0
        fi
        ;;
      *)
        # Must be a project selection — find matching ungrouped name
        local _si=0
        while (( _si < _ungrouped_count )); do
          if [[ "$MENU_RESULT" == "${_ungrouped_names[$_si]}" ]]; then
            local _target="${_ungrouped_paths[$_si]}"
            if [[ -d "$_target" ]]; then
              cd "$_target" || return
              cmd_dashboard
              return 0
            else
              printf '  %bDirectory not found:%b %s\n' "${RED}" "${RESET}" "$_target"
              _dashboard_pause
            fi
            break
          fi
          _si=$(( _si + 1 ))
        done
        ;;
    esac
  done
}

# ── Submenus for the newer features ──

# Rollouts: status, and promote/abort for a service with a live rollout
_dashboard_rollouts_menu() {
  local project_dir opts=() f svc st
  project_dir="$(dirname "$CONFIG_FILE")"
  opts[0]="Rollout status (muster rollout status)"
  for f in "${project_dir}/.muster/logs/.rollouts"/*.json; do
    [[ -f "$f" ]] || continue
    svc=$(jq -r '.service // empty' "$f" 2>/dev/null)
    st=$(jq -r '.state // empty' "$f" 2>/dev/null)
    [[ "$svc" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || continue
    case "$st" in
      paused|awaiting_promotion|degraded)
        opts[${#opts[@]}]="Promote ${svc}"
        opts[${#opts[@]}]="Abort ${svc}"
        ;;
    esac
  done
  opts[${#opts[@]}]="Back"
  menu_select "Rollouts" "${opts[@]}"
  case "$MENU_RESULT" in
    "Rollout status"*)
      ( source "$MUSTER_ROOT/lib/commands/rollout.sh"; cmd_rollout status )
      _dashboard_pause
      ;;
    "Promote "*)
      ( source "$MUSTER_ROOT/lib/commands/rollout.sh"; cmd_promote "${MENU_RESULT#Promote }" )
      _dashboard_pause
      ;;
    "Abort "*)
      ( source "$MUSTER_ROOT/lib/commands/rollout.sh"; cmd_abort "${MENU_RESULT#Abort }" )
      _dashboard_pause
      ;;
  esac
}

# muster env / muster flag at a glance
_dashboard_env_menu() {
  menu_select "Env & flags" \
    "Check env (muster env check)" \
    "List keys (muster env list)" \
    "List flags (muster flag list)" \
    "Back"
  case "$MENU_RESULT" in
    "Check env"*) ( source "$MUSTER_ROOT/lib/commands/env.sh"; cmd_env check ); _dashboard_pause ;;
    "List keys"*) ( source "$MUSTER_ROOT/lib/commands/env.sh"; cmd_env list ); _dashboard_pause ;;
    "List flags"*) ( source "$MUSTER_ROOT/lib/commands/flag.sh"; cmd_flag list ); _dashboard_pause ;;
  esac
}

# Assistant: about this project, or about one of the fleet servers
_dashboard_ask_menu() {
  local opts=("This project") m
  if fleet_cfg_has_any 2>/dev/null || [[ -f "$(dirname "$CONFIG_FILE")/remotes.json" ]]; then
    source "$MUSTER_ROOT/lib/core/fleet.sh"
    if fleet_load_config 2>/dev/null; then
      while IFS= read -r m; do
        [[ -n "$m" ]] && opts[${#opts[@]}]="Server: ${m}"
      done < <(fleet_machines 2>/dev/null)
    fi
  fi
  opts[${#opts[@]}]="Back"
  menu_select "Ask the assistant about" "${opts[@]}"
  case "$MENU_RESULT" in
    "This project")
      ( source "$MUSTER_ROOT/lib/commands/ask.sh"; cmd_ask )
      _dashboard_pause
      ;;
    "Server: "*)
      ( source "$MUSTER_ROOT/lib/commands/ask.sh"; cmd_ask --server "${MENU_RESULT#Server: }" )
      _dashboard_pause
      ;;
  esac
}

# One place to find the set-up-once features
_dashboard_integrations_menu() {
  local project_dir env_label="Set up env + secrets (muster env init)"
  project_dir="$(dirname "$CONFIG_FILE")"
  [[ -d "${project_dir}/.muster/env" ]] && env_label="Env + secrets: check (muster env check)"
  menu_select "Integrations" \
    "GitHub Actions workflow (muster ci init github)" \
    "GitLab CI pipeline (muster ci init gitlab)" \
    "Claude / Cursor / VS Code (muster mcp install)" \
    "$env_label" \
    "Fleet Cloud: pair this server (muster cloud connect)" \
    "Shell completion (muster completion)" \
    "Back"
  case "$MENU_RESULT" in
    "GitHub Actions"*) ( source "$MUSTER_ROOT/lib/commands/ci.sh"; cmd_ci init github ); _dashboard_pause ;;
    "GitLab CI"*) ( source "$MUSTER_ROOT/lib/commands/ci.sh"; cmd_ci init gitlab ); _dashboard_pause ;;
    "Claude / Cursor"*)
      menu_select "Which MCP client?" "claude" "claude-desktop" "cursor" "vscode" "Back"
      case "$MENU_RESULT" in
        Back|__back__) ;;
        *) ( source "$MUSTER_ROOT/lib/commands/mcp.sh"; cmd_mcp install "$MENU_RESULT" ); _dashboard_pause ;;
      esac
      ;;
    "Set up env"*) ( source "$MUSTER_ROOT/lib/commands/env.sh"; cmd_env init ); _dashboard_pause ;;
    "Env + secrets"*) ( source "$MUSTER_ROOT/lib/commands/env.sh"; cmd_env check ); _dashboard_pause ;;
    "Fleet Cloud"*) ( source "$MUSTER_ROOT/lib/commands/cloud.sh"; cmd_cloud connect ); _dashboard_pause ;;
    "Shell completion"*)
      ( source "$MUSTER_ROOT/lib/commands/completion.sh"; _completion_usage )
      _dashboard_pause
      ;;
  esac
}

cmd_dashboard() {
  # Disable strict unset checking in the TUI — many variables are conditionally set
  # and set -u causes silent exits that are hard to debug
  set +u

  if [[ ! -t 0 ]]; then
    printf '%b\n' "${RED}Error: interactive terminal required${RESET}" >&2
    printf '%b\n' "Use flag-based setup instead: muster setup --help" >&2
    set -u
    return 1
  fi

  # If not inside a project, show the home screen
  if ! find_config &>/dev/null; then
    _dashboard_home
    local _rc=$?
    set -u
    return $_rc
  fi

  # Kick off background update check (non-blocking)
  update_check_start

  # Detect fleet membership for current project
  load_config
  source "$MUSTER_ROOT/lib/core/groups.sh"
  local _fleet_key="" _fleet_display=""
  local _project_abs
  _project_abs="$(cd "$(dirname "$CONFIG_FILE")" 2>/dev/null && pwd)"
  # Check fleet dirs first, then legacy groups.json
  while IFS= read -r _gk; do
    [[ -z "$_gk" ]] && continue
    local _gpcount
    _gpcount=$(groups_project_count "$_gk" 2>/dev/null)
    [[ -z "$_gpcount" ]] && _gpcount=0
    local _gpi=0
    while (( _gpi < _gpcount )); do
      local _gp_desc
      _gp_desc=$(groups_project_desc "$_gk" "$_gpi" 2>/dev/null)
      # Match local project paths
      if [[ -n "$_gp_desc" && "$_gp_desc" != *"@"* && "$_gp_desc" != *"(cloud)"* ]]; then
        local _gp_abs
        _gp_abs="$(cd "$_gp_desc" 2>/dev/null && pwd)" || true
        if [[ "$_gp_abs" == "$_project_abs" ]]; then
          _fleet_key="$_gk"
          _fleet_display="$_gk"
          break 2
        fi
      fi
      _gpi=$(( _gpi + 1 ))
    done
  done < <(groups_list 2>/dev/null)

  # Save dashboard PID so fleet deploys can signal us to refresh
  local _dash_proj_dir
  _dash_proj_dir="$(dirname "$CONFIG_FILE")"
  printf '%s\n' "$$" > "${_dash_proj_dir}/.muster/.dashboard_pid"
  # Clean up PID file on exit
  trap 'rm -f "'"${_dash_proj_dir}"'/.muster/.dashboard_pid"; cleanup_term' EXIT
  # Trap USR1 — interrupts read -t on Linux, triggering immediate refresh
  trap 'true' USR1

  # "Next step" is recomputed every 20s or after any action
  source "$MUSTER_ROOT/lib/core/hook_security.sh"
  local _ns_at=0

  while true; do
    _dashboard_header

    # Collect background update check result
    update_check_collect
    if [[ "$MUSTER_UPDATE_AVAILABLE" == "true" ]]; then
      local _banner_ver=""
      [[ -n "$_MUSTER_LATEST_TAG" ]] && _banner_ver=" (${_MUSTER_LATEST_TAG})"
      printf '  %b!%b %bUpdate available%s — run muster update%b\n' "${YELLOW}" "${RESET}" "${DIM}" "$_banner_ver" "${RESET}"
      echo ""
    fi

    # Build context overlap detection (refresh cache if stale)
    local _bc_issue_count=0
    if _build_context_cache_stale; then
      _build_context_detect
    fi
    if _build_context_read_cache; then
      _bc_issue_count=${#_BUILD_CONTEXT_ISSUES[@]}
      printf '  %b!%b %bBuild context overlap — %d issue%s%b\n' \
        "${YELLOW}" "${RESET}" "${DIM}" "$_bc_issue_count" \
        "$( (( _bc_issue_count > 1 )) && echo s)" "${RESET}"
      echo ""
    fi

    # Fleet info with remote machine status
    if [[ -n "$_fleet_key" ]] && has_cmd jq; then
      printf '  %b○%b %bFleet:%b %s\n' "${ACCENT}" "${RESET}" "${DIM}" "${RESET}" "$_fleet_display"

      # Show remote machines with status
      local _fleet_total _fi=0
      _fleet_total=$(groups_project_count "$_fleet_key")
      local _status_dir="$HOME/.muster/.fleet_status"
      mkdir -p "$_status_dir" 2>/dev/null

      while (( _fi < _fleet_total )); do
        local _fp_desc
        _fp_desc=$(groups_project_desc "$_fleet_key" "$_fi" 2>/dev/null)

        # Show remote machines (desc contains @)
        if [[ -n "$_fp_desc" && "$_fp_desc" == *"@"* ]]; then
          local _machine_label="$_fp_desc"
          local _fp_name
          _fp_name=$(groups_project_name "$_fleet_key" "$_fi" 2>/dev/null)

          local _cache_key
          _cache_key=$(printf '%s' "$_fp_desc" | tr '@: ' '___')
          local _cache_file="${_status_dir}/${_cache_key}"
          local _machine_status="unknown"

          # Read cached status
          if [[ -f "$_cache_file" ]]; then
            _machine_status=$(cat "$_cache_file" 2>/dev/null)
          fi

          # Kick off background check if not cloud
          if [[ "$_fp_desc" != *"(cloud)"* ]]; then
            _groups_load_remote "$_fleet_key" "$_fi" 2>/dev/null || true
            if [[ -n "$_GP_HOST" ]]; then
              ( ssh -o ConnectTimeout=3 -o BatchMode=yes -o StrictHostKeyChecking=${MUSTER_SSH_HOSTKEY_CHECK:-accept-new} \
                  -p "${_GP_PORT:-22}" "${_GP_USER}@${_GP_HOST}" "echo online" >"$_cache_file" 2>/dev/null \
                || printf 'offline' >"$_cache_file" ) &
            fi
          fi

          local _status_icon _status_color
          case "$_machine_status" in
            online)  _status_icon="●"; _status_color="$GREEN" ;;
            offline) _status_icon="●"; _status_color="$RED" ;;
            *)       _status_icon="○"; _status_color="$GRAY" ;;
          esac

          printf '    %b%s%b %s %b%s%b\n' \
            "$_status_color" "$_status_icon" "${RESET}" \
            "$_machine_label" "${DIM}" "$_machine_status" "${RESET}"
        fi

        _fi=$(( _fi + 1 ))
      done

      # Show group deploy lock status on host
      if [[ -f "$HOME/.muster/.group_deploying" ]]; then
        local _gd_name
        _gd_name=$(cat "$HOME/.muster/.group_deploying" 2>/dev/null)
        printf '    %b⟳ deploying %s%b\n' "${YELLOW}" "${_gd_name:-...}" "${RESET}"
      fi

      echo ""
    elif [[ -n "$_fleet_display" ]]; then
      printf '  %b○%b %bFleet:%b %s\n' "${ACCENT}" "${RESET}" "${DIM}" "${RESET}" "$_fleet_display"
      echo ""
    fi

    # Collect available actions
    local actions=()
    local project_dir
    project_dir="$(dirname "$CONFIG_FILE")"

    # Single context-aware "Next step" line; Enter runs it
    if (( $(date +%s) - _ns_at > 20 )); then
      _next_step "$project_dir"
      _ns_at=$(date +%s)
    fi
    if [[ -n "$NEXT_STEP_TEXT" ]]; then
      local _ns_color="$ACCENT"
      [[ "$NEXT_STEP_KIND" == "failure" || "$NEXT_STEP_KIND" == "lock" ]] && _ns_color="$YELLOW"
      local _ns_text="$NEXT_STEP_TEXT" _ns_max=$(( TERM_COLS - 10 ))
      (( _ns_max < 10 )) && _ns_max=10
      (( ${#_ns_text} > _ns_max )) && _ns_text="${_ns_text:0:$(( _ns_max - 3 ))}..."
      printf '  %b→ Next:%b %s\n' "$_ns_color" "${RESET}" "$_ns_text"
    fi
    local services
    services=$(config_services)

    # Check for active fleet deploy
    local _fleet_deploying_now=false _fleet_deploy_src=""
    if [[ -f "${project_dir}/.muster/.fleet_deploying" ]]; then
      _fleet_deploying_now=true
      _fleet_deploy_src=$(cat "${project_dir}/.muster/.fleet_deploying" 2>/dev/null)
    fi

    if [[ "$_fleet_deploying_now" == "true" ]]; then
      actions[${#actions[@]}]="Cancel fleet deploy"
    fi
    actions[${#actions[@]}]="Deploy"

    local has_rollback=false has_logs=false
    while IFS= read -r svc; do
      [[ -z "$svc" ]] && continue
      local hook_dir="${project_dir}/.muster/hooks/${svc}"
      [[ -x "${hook_dir}/rollback.sh" ]] && has_rollback=true
      [[ -x "${hook_dir}/logs.sh" ]] && has_logs=true
    done <<< "$services"

    actions[${#actions[@]}]="Status"
    [[ "$has_logs" == "true" ]] && actions[${#actions[@]}]="Logs"
    [[ "$has_rollback" == "true" ]] && actions[${#actions[@]}]="Rollback"
    local _doctor_label="Doctor"
    if (( _bc_issue_count > 0 )); then
      _doctor_label="Doctor !"
    fi
    actions[${#actions[@]}]="$_doctor_label"

    # Rollouts: a progressive strategy is configured or a rollout is live
    local _has_ro=false _rf
    for _rf in "${project_dir}/.muster/logs/.rollouts"/*.json; do
      [[ -f "$_rf" ]] && { _has_ro=true; break; }
    done
    if [[ "$_has_ro" == "false" ]] && has_cmd jq \
      && jq -e '[.services[]? | (.strategy // "rolling") | if type == "string" then . else (.type // "rolling") end] | any(. != "rolling")' "$CONFIG_FILE" >/dev/null 2>&1; then
      _has_ro=true
    fi
    [[ "$_has_ro" == "true" ]] && actions[${#actions[@]}]="Rollouts"

    # Config, secrets and flags (muster env)
    [[ -d "${project_dir}/.muster/env" ]] && actions[${#actions[@]}]="Env & flags"

    # Muster Assistant (Fleet Cloud login, not turned off)
    declare -F _assistant_available >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/assistant.sh"
    _assistant_available 2>/dev/null && actions[${#actions[@]}]="Ask the assistant"

    # Add Fleet action if remotes.json or fleet dirs exist
    if [[ -f "${project_dir}/remotes.json" ]] || fleet_cfg_has_any 2>/dev/null; then
      actions[${#actions[@]}]="Fleet"
    fi

    # Fleet action — show fleet this project belongs to, or generic Groups
    if [[ -n "$_fleet_key" ]]; then
      actions[${#actions[@]}]="Fleet: ${_fleet_display}"
    elif fleet_cfg_has_any 2>/dev/null; then
      local _fcount=0
      while IFS= read -r _fl; do
        [[ -n "$_fl" ]] && _fcount=$(( _fcount + 1 ))
      done < <(fleets_list 2>/dev/null)
      if (( _fcount > 0 )); then
        actions[${#actions[@]}]="Groups"
      fi
    elif [[ -f "$GROUPS_CONFIG_FILE" ]] && has_cmd jq; then
      local _gcount
      _gcount=$(jq '.groups | length' "$GROUPS_CONFIG_FILE" 2>/dev/null)
      if [[ -n "$_gcount" && "$_gcount" != "0" ]]; then
        actions[${#actions[@]}]="Groups"
      fi
    fi

    # Trust requests badge
    local _trust_pending_count=0
    if [[ -f "$HOME/.muster/fleet/pending.json" ]] && has_cmd jq; then
      _trust_pending_count=$(jq 'length' "$HOME/.muster/fleet/pending.json" 2>/dev/null)
      [[ -z "$_trust_pending_count" || "$_trust_pending_count" == "null" ]] && _trust_pending_count=0
    fi
    if (( _trust_pending_count > 0 )); then
      actions[${#actions[@]}]="Trust requests (${_trust_pending_count} pending)"
    fi

    actions[${#actions[@]}]="Settings"

    # Add installed skills from project and global dirs (check for updates via cached registry)
    local _project_skills_dir=""
    if [[ -n "${CONFIG_FILE:-}" ]]; then
      _project_skills_dir="$(dirname "$CONFIG_FILE")/.muster/skills"
    fi
    local _global_skills_dir="${HOME}/.muster/skills"
    local _registry_cache="${HOME}/.muster/.registry_cache.json"
    local _registry_stale="true"

    # Fetch registry if cache is missing or older than 5 minutes
    if [[ -f "$_registry_cache" ]]; then
      local _cache_age=0
      if has_cmd stat; then
        local _cache_mtime _now
        _cache_mtime=$(stat -c %Y "$_registry_cache" 2>/dev/null || stat -f %m "$_registry_cache" 2>/dev/null || echo 0)
        _now=$(date +%s)
        _cache_age=$(( _now - _cache_mtime ))
      fi
      if (( _cache_age < 300 )); then
        _registry_stale="false"
      fi
    fi
    # Refresh in the background (never blocks the menu; next refresh uses it)
    if [[ "$_registry_stale" == "true" && -z "${_DASH_REGISTRY_PID:-}" ]] && has_cmd curl; then
      (
        curl -fsSL --max-time 5 "https://raw.githubusercontent.com/Muster-dev/muster-skills/main/registry.json" \
          -o "${_registry_cache}.tmp" 2>/dev/null \
          || curl -fsSL --max-time 5 "https://raw.githubusercontent.com/ImJustRicky/muster-skills/main/registry.json" \
          -o "${_registry_cache}.tmp" 2>/dev/null
        if [[ -s "${_registry_cache}.tmp" ]]; then
          mv "${_registry_cache}.tmp" "$_registry_cache"
        else
          rm -f "${_registry_cache}.tmp"
          touch "$_registry_cache" 2>/dev/null   # don't retry every refresh while offline
        fi
      ) >/dev/null 2>&1 &
      _DASH_REGISTRY_PID=$!
    elif [[ -n "${_DASH_REGISTRY_PID:-}" ]] && ! kill -0 "$_DASH_REGISTRY_PID" 2>/dev/null; then
      _DASH_REGISTRY_PID=""
    fi

    # Track skill names to skip global duplicates
    local _seen_skills=""

    # Helper: add skills from a directory to the actions menu
    _dashboard_add_skills_from() {
      local _sdir="$1"
      [[ ! -d "$_sdir" ]] && return
      for _skill_dir in "${_sdir}"/*/; do
        [[ ! -d "$_skill_dir" ]] && continue
        local _sname _sdisplay
        _sname=$(basename "$_skill_dir")

        # Skip if already seen (project takes priority)
        case " $_seen_skills " in
          *" $_sname "*) continue ;;
        esac
        _seen_skills="${_seen_skills} ${_sname}"

        _sdisplay="$_sname"
        local _local_ver=""
        if [[ -f "${_skill_dir}/skill.json" ]]; then
          local _jname=""
          if has_cmd jq; then
            _jname=$(jq -r '.name // ""' "${_skill_dir}/skill.json")
            _local_ver=$(jq -r '.version // ""' "${_skill_dir}/skill.json")
          elif has_cmd python3; then
            _jname=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('name',''))" "${_skill_dir}/skill.json" 2>/dev/null)
            _local_ver=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('version',''))" "${_skill_dir}/skill.json" 2>/dev/null)
          fi
          if [[ -n "$_jname" ]]; then
            _sdisplay="$_jname"
          fi
        fi

        # Check registry for newer version
        local _update_tag=""
        if [[ -f "$_registry_cache" ]] && has_cmd jq && [[ -n "$_local_ver" ]]; then
          local _remote_ver=""
          _remote_ver=$(jq -r --arg n "$_sdisplay" '.skills[] | select(.name == $n) | .version // ""' "$_registry_cache" 2>/dev/null)
          if [[ -n "$_remote_ver" && "$_remote_ver" != "$_local_ver" ]]; then
            _update_tag=" <- update"
          fi
        fi

        local _mode_tag=""
        if [[ -f "${_skill_dir}/.enabled" ]]; then
          local _hooks_raw=""
          if has_cmd jq && [[ -f "${_skill_dir}/skill.json" ]]; then
            _hooks_raw=$(jq -r '(.hooks // []) | join(", ")' "${_skill_dir}/skill.json")
          fi
          if [[ -n "$_hooks_raw" ]]; then
            local _hooks_short
            _hooks_short=$(printf '%s' "$_hooks_raw" | sed 's/post-//g; s/pre-/pre-/g')
            _mode_tag=" (${_hooks_short})"
          else
            _mode_tag=" (active)"
          fi
        fi

        actions[${#actions[@]}]="Skill: ${_sdisplay}${_mode_tag}${_update_tag}"
      done
    }

    # Project skills first, then global (duplicates skipped)
    [[ -n "$_project_skills_dir" ]] && _dashboard_add_skills_from "$_project_skills_dir"
    _dashboard_add_skills_from "$_global_skills_dir"

    # Less frequent actions live one level down so the menu fits 24 rows
    actions[${#actions[@]}]="More…"
    if [[ "$MUSTER_UPDATE_AVAILABLE" == "true" ]]; then
      actions[${#actions[@]}]="Update muster"
    fi
    actions[${#actions[@]}]="Quit"

    # The Next line already separates the panel from the menu
    [[ -z "$NEXT_STEP_TEXT" ]] && _dashboard_rule

    # Put the suggested next step first so Enter runs it
    if [[ -n "$NEXT_STEP_ACTION" ]]; then
      local _ordered=("$NEXT_STEP_ACTION") _a
      for _a in "${actions[@]}"; do
        [[ "$_a" == "$NEXT_STEP_ACTION" ]] && continue
        _ordered[${#_ordered[@]}]="$_a"
      done
      actions=("${_ordered[@]}")
    fi

    MENU_TIMEOUT=5
    menu_select "Actions" "${actions[@]}"
    # MENU_TIMEOUT is read by menu_select (lib/tui/menu.sh)
    # shellcheck disable=SC2034
    MENU_TIMEOUT=0

    # q quits; Escape from the main menu just redraws the dashboard
    if [[ "$MENU_RESULT" == "__back__" ]]; then
      if [[ "${MENU_KEY:-}" == "q" ]]; then
        echo ""
        exit 0
      fi
      continue
    fi

    # Any real action may change what the next step is
    [[ "$MENU_RESULT" != "__timeout__" ]] && _ns_at=0

    if [[ "$MENU_RESULT" == "More…" ]]; then
      menu_select "More" "Preview deploy" "History" "Cleanup" "Integrations" "Skill Marketplace" "Home" "Back"
      [[ "$MENU_RESULT" == "Back" || "$MENU_RESULT" == "__back__" ]] && continue
    fi

    case "$MENU_RESULT" in
      "__timeout__")
        continue
        ;;
      "Preview deploy")
        ( source "$MUSTER_ROOT/lib/commands/deploy.sh"; cmd_deploy --dry-run )
        _dashboard_pause
        ;;
      "Explain last failure")
        source "$MUSTER_ROOT/lib/commands/explain.sh"
        cmd_explain --last --fix
        _dashboard_pause
        ;;
      "Insights")
        ( source "$MUSTER_ROOT/lib/commands/insights.sh"; cmd_insights ${NEXT_STEP_SERVICE:+"$NEXT_STEP_SERVICE"} )
        _dashboard_pause
        ;;
      "Approve hooks")
        source "$MUSTER_ROOT/lib/commands/hooks.sh"
        cmd_hooks approve
        _dashboard_pause
        ;;
      "Doctor --fix")
        source "$MUSTER_ROOT/lib/commands/doctor.sh"
        cmd_doctor --fix
        _dashboard_pause
        ;;
      "Rollout: promote or abort")
        local _ro_svc="$NEXT_STEP_SERVICE"
        if [[ -n "$_ro_svc" ]]; then
          menu_select "${NEXT_STEP_TEXT%% — *}" "Promote (muster promote ${_ro_svc})" "Promote to 100% (muster promote ${_ro_svc} --full)" "Abort (muster abort ${_ro_svc})" "Back"
          # Subshells: promote/abort install their own traps and locks
          case "$MENU_RESULT" in
            "Promote (muster promote"*) ( source "$MUSTER_ROOT/lib/commands/rollout.sh"; cmd_promote "$_ro_svc" ) ;;
            "Promote to 100%"*) ( source "$MUSTER_ROOT/lib/commands/rollout.sh"; cmd_promote "$_ro_svc" --full ) ;;
            "Abort"*) ( source "$MUSTER_ROOT/lib/commands/rollout.sh"; cmd_abort "$_ro_svc" ) ;;
          esac
          [[ "$MENU_RESULT" == "Back" || "$MENU_RESULT" == "__back__" ]] || _dashboard_pause
        fi
        ;;
      "Fix env")
        ( source "$MUSTER_ROOT/lib/commands/env.sh"; cmd_env check )
        if [[ -n "$NEXT_STEP_CMD" && "$NEXT_STEP_CMD" == "muster env set "* && -t 0 ]]; then
          printf '  Run %b%s%b now? [y/N] ' "$BOLD" "$NEXT_STEP_CMD" "$RESET"
          local _fe_ans=""
          IFS= read -r _fe_ans || _fe_ans=""
          if [[ "$_fe_ans" =~ ^[Yy] ]]; then
            local _fe_args=()
            read -r -a _fe_args <<<"${NEXT_STEP_CMD#muster env }"
            ( source "$MUSTER_ROOT/lib/commands/env.sh"; cmd_env "${_fe_args[@]}" )
          fi
        elif [[ -n "$NEXT_STEP_CMD" ]]; then
          printf '  %bFix: %s%b\n' "$DIM" "$NEXT_STEP_CMD" "$RESET"
        fi
        _dashboard_pause
        ;;
      "Cancel fleet deploy")
        local _cancel_file="${project_dir}/.muster/.fleet_deploying"
        if [[ -f "$_cancel_file" ]]; then
          # Read fleet marker: line 1 = source, line 2 = event log offset
          local _fleet_source="" _evt_before=0
          _fleet_source=$(head -1 "$_cancel_file" 2>/dev/null)
          _evt_before=$(sed -n '2p' "$_cancel_file" 2>/dev/null)
          [[ -z "$_evt_before" ]] && _evt_before=0

          # Remove fleet marker → SSH cancel watcher detects within 1s
          rm -f "$_cancel_file"

          # Direct process kill for immediate stop
          local _lock_file="${project_dir}/.muster/deploy.lock"
          if [[ -f "$_lock_file" ]]; then
            local _deploy_pid=""
            if has_cmd jq; then
              _deploy_pid=$(jq -r '.pid // empty' "$_lock_file" 2>/dev/null)
            elif has_cmd python3; then
              _deploy_pid=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('pid',''))" "$_lock_file" 2>/dev/null)
            fi
            if [[ -n "$_deploy_pid" ]] && kill -0 "$_deploy_pid" 2>/dev/null; then
              # Kill deploy process and its direct children only.
              # Do NOT use pkill -f — it matches the SSH wrapper's command
              # line too, preventing it from exiting cleanly with code 130.
              kill -KILL "$_deploy_pid" 2>/dev/null
              pkill -KILL -P "$_deploy_pid" 2>/dev/null
            fi
            rm -f "$_lock_file"
          fi

          # Clean up per-service locks left by the cancelled deploy
          rm -f "${project_dir}/.muster/locks/"*.lock 2>/dev/null

          ok "Fleet deploy cancelled"

          # Rollback services that were already deployed in this session
          local _events_file="${project_dir}/.muster/logs/deploy-events.log"
          if [[ -f "$_events_file" ]] && has_cmd jq; then
            local _rollback_svcs=()
            while IFS= read -r _rsvc; do
              [[ -n "$_rsvc" ]] && _rollback_svcs[${#_rollback_svcs[@]}]="$_rsvc"
            done < <(tail -n +"$(( _evt_before + 1 ))" "$_events_file" 2>/dev/null \
              | jq -r 'select(.action=="deploy" and (.status=="ok" or .status=="unhealthy")) | .service' 2>/dev/null \
              | sort -u)

            if [[ ${#_rollback_svcs[@]} -gt 0 ]]; then
              echo ""
              warn "Rolling back ${#_rollback_svcs[@]} deployed service(s)..."
              source "$MUSTER_ROOT/lib/commands/rollback.sh"
              local _rsvc
              for _rsvc in "${_rollback_svcs[@]}"; do
                cmd_rollback "$_rsvc"
              done
            else
              printf '  %bNo services were fully deployed yet.%b\n' "${DIM}" "${RESET}"
            fi
          fi
        else
          info "No fleet deploy in progress"
        fi
        _dashboard_pause
        ;;
      Deploy)
        source "$MUSTER_ROOT/lib/commands/deploy.sh"
        cmd_deploy
        [[ $? -ne 2 ]] && _dashboard_pause
        ;;
      Status)
        source "$MUSTER_ROOT/lib/commands/status.sh"
        cmd_status
        _dashboard_pause
        ;;
      Logs)
        source "$MUSTER_ROOT/lib/commands/logs.sh"
        cmd_logs
        [[ $? -ne 2 ]] && _dashboard_pause
        ;;
      Rollback)
        source "$MUSTER_ROOT/lib/commands/rollback.sh"
        cmd_rollback
        [[ $? -ne 2 ]] && _dashboard_pause
        ;;
      Cleanup)
        source "$MUSTER_ROOT/lib/commands/cleanup.sh"
        cmd_cleanup
        _dashboard_pause
        ;;
      Doctor|"Doctor !")
        source "$MUSTER_ROOT/lib/commands/doctor.sh"
        cmd_doctor
        _dashboard_pause
        ;;
      History)
        source "$MUSTER_ROOT/lib/commands/history.sh"
        cmd_history
        _dashboard_pause
        ;;
      Rollouts)
        _dashboard_rollouts_menu
        ;;
      "Env & flags")
        _dashboard_env_menu
        ;;
      "Ask the assistant")
        _dashboard_ask_menu
        ;;
      Integrations)
        _dashboard_integrations_menu
        ;;
      Fleet)
        source "$MUSTER_ROOT/lib/commands/fleet.sh"
        cmd_fleet
        _dashboard_pause
        ;;
      Groups)
        source "$MUSTER_ROOT/lib/commands/group.sh"
        cmd_group
        ;;
      Fleet:\ *)
        source "$MUSTER_ROOT/lib/commands/group.sh"
        _group_detail_menu "$_fleet_key"
        ;;
      "Trust requests"*)
        source "$MUSTER_ROOT/lib/commands/trust.sh"
        _trust_cmd_manager
        ;;
      Settings)
        source "$MUSTER_ROOT/lib/commands/settings.sh"
        cmd_settings
        ;;
      Skill:\ *)
        local _selected_display="${MENU_RESULT#Skill: }"
        # Strip tags
        _selected_display="${_selected_display% <- update}"
        # Strip mode/hooks tag: " (deploy, rollback)" or " (active)"
        _selected_display="${_selected_display%% (*}"
        local _has_update="false"
        [[ "$MENU_RESULT" == *"<- update"* ]] && _has_update="true"

        # Find skill in project dir first, then global
        local _run_name="" _found_skills_dir=""
        local _search_dirs=""
        [[ -n "$_project_skills_dir" && -d "$_project_skills_dir" ]] && _search_dirs="$_project_skills_dir"
        if [[ -n "$_search_dirs" ]]; then
          _search_dirs="${_search_dirs}:${_global_skills_dir}"
        else
          _search_dirs="$_global_skills_dir"
        fi
        local _IFS_SAVE="$IFS"
        IFS=':'
        local _sd
        for _sd in $_search_dirs; do
          IFS="$_IFS_SAVE"
          for _skill_dir in "${_sd}"/*/; do
            [[ ! -d "$_skill_dir" ]] && continue
            local _cname _cdisplay
            _cname=$(basename "$_skill_dir")
            _cdisplay="$_cname"
            if [[ -f "${_skill_dir}/skill.json" ]]; then
              local _cjname=""
              if has_cmd jq; then
                _cjname=$(jq -r '.name // ""' "${_skill_dir}/skill.json")
              elif has_cmd python3; then
                _cjname=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('name',''))" "${_skill_dir}/skill.json" 2>/dev/null)
              fi
              if [[ -n "$_cjname" ]]; then
                _cdisplay="$_cjname"
              fi
            fi
            if [[ "$_cdisplay" == "$_selected_display" ]]; then
              _run_name="$_cname"
              _found_skills_dir="$_sd"
              break 2
            fi
          done
        done
        IFS="$_IFS_SAVE"

        if [[ -n "$_run_name" ]]; then
          source "$MUSTER_ROOT/lib/skills/manager.sh"
          # shellcheck disable=SC2034
          SKILLS_DIR="$_found_skills_dir"
          # Build submenu
          local _skill_opts=()
          _skill_opts[0]="Run"
          _skill_opts[${#_skill_opts[@]}]="Configure"
          if [[ -f "${_found_skills_dir}/${_run_name}/.enabled" ]]; then
            _skill_opts[${#_skill_opts[@]}]="Disable"
          else
            _skill_opts[${#_skill_opts[@]}]="Enable"
          fi
          if [[ "$_has_update" == "true" ]]; then
            _skill_opts[${#_skill_opts[@]}]="Update"
          fi
          _skill_opts[${#_skill_opts[@]}]="Remove"
          _skill_opts[${#_skill_opts[@]}]="Back"

          menu_select "${_selected_display}" "${_skill_opts[@]}"

          case "$MENU_RESULT" in
            "Run")
              skill_run "$_run_name"
              _dashboard_pause
              ;;
            "Configure")
              skill_configure "$_run_name"
              _dashboard_pause
              ;;
            "Enable")
              skill_enable "$_run_name"
              _dashboard_pause
              ;;
            "Disable")
              skill_disable "$_run_name"
              _dashboard_pause
              ;;
            "Update")
              skill_marketplace_install "$_run_name"
              _dashboard_pause
              ;;
            "Remove")
              skill_remove "$_run_name"
              _dashboard_pause
              ;;
            "Back"|"__back__")
              ;;
          esac
        fi
        ;;
      "Skill Marketplace")
        source "$MUSTER_ROOT/lib/skills/manager.sh"
        skill_marketplace
        _dashboard_pause
        ;;
      "Update muster")
        update_apply
        ;;
      Home)
        _dashboard_home
        return 0
        ;;
      Quit)
        echo ""
        exit 0
        ;;
    esac
  done
}
