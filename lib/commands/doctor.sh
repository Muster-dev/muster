#!/usr/bin/env bash
# muster/lib/commands/doctor.sh — Comprehensive project diagnostics

source "$MUSTER_ROOT/lib/core/engine.sh"

cmd_doctor() {
  local fix=false _fix_yes=false
  local _json_mode=false
  while [[ "${1:-}" == -* ]]; do
    case "$1" in
      --help|-h)
        echo "Usage: muster doctor [flags]"
        echo ""
        echo "Run project diagnostics across 8 categories (9 with muster env)."
        echo ""
        echo "Categories:"
        echo "  Platform & Tools      OS, Docker, kubectl, jq, git, SSH"
        echo "  Configuration         Config file, hooks, services, health checks"
        echo "  Stack Readiness       Docker daemon, k8s cluster, compose files"
        echo "  Connectivity          SSH remotes, fleet machines"
        echo "  Health & Runtime      Health endpoints, ports, timeouts"
        echo "  Storage & Maintenance Logs, PIDs, build context, disk space"
        echo "  Deploy Readiness      Ports, env vars, git state, stale locks"
        echo "  Environment           muster env check (when .muster/env exists)"
        echo "  Performance           Top speed-up from muster insights (timed deploys)"
        echo ""
        echo "Flags:"
        echo "  --fix           Fix what it can: safe fixes run automatically, others"
        echo "                  (start Docker, free a port, ...) ask first"
        echo "  --yes           With --fix: run every available fix without asking"
        echo "  --json          Output as JSON"
        echo "  -h, --help      Show this help"
        return 0
        ;;
      --fix) fix=true; shift ;;
      --yes|-y) _fix_yes=true; shift ;;
      --json) _json_mode=true; shift ;;
      *)
        _unknown_flag "$1" doctor
        return 1
        ;;
    esac
  done

  load_config
  source "$MUSTER_ROOT/lib/core/build_context.sh"
  source "$MUSTER_ROOT/lib/tui/spinner.sh"
  source "$MUSTER_ROOT/lib/core/preflight.sh"
  source "$MUSTER_ROOT/lib/core/remote.sh"

  # Auth gate: JSON mode requires valid token
  if [[ "$_json_mode" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "read" || return 1
  fi

  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"

  # ── Counters via temp file (survives subshells) ──
  local _DOC_COUNTS
  _DOC_COUNTS=$(mktemp 2>/dev/null || echo "/tmp/muster-doc-$$")
  printf '0 0 0\n' > "$_DOC_COUNTS"

  _doc_bump() {
    local _p _w _f
    read _p _w _f < "$_DOC_COUNTS"
    case "$1" in
      pass) _p=$((_p + 1)) ;; warn) _w=$((_w + 1)) ;; fail) _f=$((_f + 1)) ;;
    esac
    printf '%d %d %d\n' "$_p" "$_w" "$_f" > "$_DOC_COUNTS"
  }

  # JSON mode: collect checks
  local _JSON_FILE
  _JSON_FILE=$(mktemp 2>/dev/null || echo "/tmp/muster-doc-json-$$")
  printf '' > "$_JSON_FILE"

  # Args: name status category [fix] — fix: what `doctor --fix` would do
  # (marks the check fixable)
  _doc_json_add() {
    local _name="$1" _status="$2" _cat="$3" _fix="${4:-}"
    local _sep="" _fixable=false _fix_json="null"
    [[ -s "$_JSON_FILE" ]] && _sep=","
    if [[ -n "$_fix" && "$_status" != "pass" ]]; then
      _fixable=true
      _fix_json=$(_json_str "$_fix")
    fi
    printf '%s{"name":%s,"status":"%s","category":%s,"fixable":%s,"fix":%s}' \
      "$_sep" "$(_json_str "$_name")" "$_status" "$(_json_str "$_cat")" "$_fixable" "$_fix_json" >> "$_JSON_FILE"
  }

  # Current category for JSON tagging
  local _DOC_CAT=""

  _doc_pass() {
    _doc_bump pass
    if [[ "$_json_mode" == "true" ]]; then
      _doc_json_add "$1" "pass" "$_DOC_CAT"
    elif [[ "$MUSTER_MINIMAL" == "true" ]]; then
      printf 'PASS: %s\n' "$1"
    else
      printf '%b\n' "  ${GREEN}✓${RESET} $1"
    fi
  }
  _doc_warn() {
    _doc_bump warn
    if [[ "$_json_mode" == "true" ]]; then
      _doc_json_add "$1" "warn" "$_DOC_CAT" "${2:-}"
    elif [[ "$MUSTER_MINIMAL" == "true" ]]; then
      printf 'WARN: %s\n' "$1"
    else
      printf '%b\n' "  ${YELLOW}!${RESET} $1"
    fi
  }
  _doc_fail() {
    _doc_bump fail
    if [[ "$_json_mode" == "true" ]]; then
      _doc_json_add "$1" "fail" "$_DOC_CAT" "${2:-}"
    elif [[ "$MUSTER_MINIMAL" == "true" ]]; then
      printf 'FAIL: %s\n' "$1"
    else
      printf '%b\n' "  ${RED}✗${RESET} $1"
    fi
  }
  _doc_detail() {
    if [[ "$_json_mode" == "false" && "$MUSTER_MINIMAL" != "true" ]]; then
      printf '%b\n' "    ${DIM}$1${RESET}"
    fi
  }

  # ── Grouping: "Needs attention" vs "Fine" ──
  # Each category's output is split into problem lines (✗ / ! and their
  # detail lines) and a count of passing checks, printed at the end.
  local _DOC_G_NAMES=() _DOC_G_FINE=() _DOC_G_ATTN=()
  _doc_collect_category() {
    local _name="$1" _output="$2" _line _fine=0 _attn="" _last=""
    local _ok_mark="✓"
    while IFS= read -r _line; do
      [[ -z "$_line" ]] && continue
      case "$_line" in
        *"${_ok_mark}"*) _fine=$(( _fine + 1 )); _last="pass" ;;
        "    "*) [[ "$_last" == "attn" ]] && _attn="${_attn}  ${_line}"$'\n' ;;
        *) _attn="${_attn}  ${_line}"$'\n'; _last="attn" ;;
      esac
    done <<< "$_output"
    local _i=${#_DOC_G_NAMES[@]}
    _DOC_G_NAMES[$_i]="$_name"
    _DOC_G_FINE[$_i]=$_fine
    _DOC_G_ATTN[$_i]="$_attn"
  }

  _doc_print_groups() {
    local _i=0 _any=false _fine_list="" _total_fine=0
    while (( _i < ${#_DOC_G_NAMES[@]} )); do
      [[ -n "${_DOC_G_ATTN[$_i]}" ]] && _any=true
      _i=$(( _i + 1 ))
    done
    if [[ "$_any" == "true" ]]; then
      echo ""
      printf '  %b%bNeeds attention%b\n' "${BOLD}" "${YELLOW}" "${RESET}"
      _i=0
      while (( _i < ${#_DOC_G_NAMES[@]} )); do
        if [[ -n "${_DOC_G_ATTN[$_i]}" ]]; then
          printf '  %b%s%b\n' "${DIM}" "${_DOC_G_NAMES[$_i]}" "${RESET}"
          printf '%s' "${_DOC_G_ATTN[$_i]}"
        fi
        _i=$(( _i + 1 ))
      done
      echo ""
    fi
    _i=0
    while (( _i < ${#_DOC_G_NAMES[@]} )); do
      if (( _DOC_G_FINE[_i] > 0 )); then
        _fine_list="${_fine_list}${_fine_list:+ · }${_DOC_G_NAMES[$_i]} (${_DOC_G_FINE[$_i]})"
        _total_fine=$(( _total_fine + _DOC_G_FINE[_i] ))
      fi
      _i=$(( _i + 1 ))
    done
    if (( _total_fine > 0 )); then
      printf '  %b%bFine%b %b— %d checks passed%b\n' "${BOLD}" "${GREEN}" "${RESET}" "${DIM}" "$_total_fine" "${RESET}"
      # Wrap the category list to the terminal (max 76 columns)
      local _fw=$(( TERM_COLS - 4 )) _fl="" _part
      (( _fw > 76 )) && _fw=76
      (( _fw < 30 )) && _fw=30
      while [[ -n "$_fine_list" ]]; do
        _part="${_fine_list%% · *}"
        if [[ "$_part" == "$_fine_list" ]]; then _fine_list=""; else _fine_list="${_fine_list#* · }"; fi
        if [[ -n "$_fl" ]] && (( ${#_fl} + 3 + ${#_part} > _fw )); then
          printf '  %b%s%b\n' "${DIM}" "$_fl" "${RESET}"
          _fl="$_part"
        else
          _fl="${_fl}${_fl:+ · }${_part}"
        fi
      done
      [[ -n "$_fl" ]] && printf '  %b%s%b\n' "${DIM}" "$_fl" "${RESET}"
      [[ "$MUSTER_VERBOSE" != "true" ]] && printf '  %b(--verbose lists every check)%b\n' "${DIM}" "${RESET}"
      echo ""
    fi
  }

  # ── Category runner ──
  _doc_run_category() {
    local _cat_name="$1" _spinner_msg="$2" _cat_fn="$3"
    _DOC_CAT="$_cat_name"

    if [[ "$_json_mode" == "false" && "$MUSTER_MINIMAL" != "true" ]]; then
      start_spinner "$_spinner_msg"
      # Keep the watchdog's file descriptors out of the caller's pipe.
      # Otherwise a cancelled 30s timer can keep command substitution waiting.
      local _cat_output="" _cat_tmp _cat_rc=0
      if ! _cat_tmp=$(mktemp); then
        stop_spinner
        _doc_fail "Could not create a temporary file for $_cat_name"
        return 1
      fi
      _run_with_timeout 30 "$_cat_fn" > "$_cat_tmp" 2>&1 || _cat_rc=$?
      if (( _cat_rc == 124 )); then
        _doc_fail "$_cat_name timed out after 30 seconds" >> "$_cat_tmp"
      fi
      _cat_output=$(cat "$_cat_tmp" 2>/dev/null)
      rm -f "$_cat_tmp"
      stop_spinner
      if [[ "$MUSTER_VERBOSE" == "true" ]]; then
        printf '  %b%b%s%b\n' "${BOLD}" "${WHITE}" "$_cat_name" "${RESET}"
        [[ -n "$_cat_output" ]] && printf '%s\n' "$_cat_output"
        echo ""
      fi
      _doc_collect_category "$_cat_name" "$_cat_output"
    else
      "$_cat_fn"
    fi
  }

  # ── Detect stack type from hooks ──
  local _needs_docker=false _needs_kubectl=false _needs_compose=false
  local hooks_dir="${project_dir}/.muster/hooks"
  if [[ -d "$hooks_dir" ]]; then
    local _all_hooks=""
    for _hf in "$hooks_dir"/*/*.sh; do
      [[ -f "$_hf" ]] || continue
      _all_hooks="${_all_hooks}
$(cat "$_hf" 2>/dev/null)"
    done
    case "$_all_hooks" in *docker\ build*|*docker\ push*) _needs_docker=true ;; esac
    case "$_all_hooks" in *kubectl*) _needs_kubectl=true ;; esac
    case "$_all_hooks" in *docker\ compose*|*docker-compose*) _needs_compose=true ;; esac
  fi

  # Get services list once
  local services
  services=$(config_services)

  # ── Header ──
  if [[ "$_json_mode" == "false" && "$MUSTER_MINIMAL" != "true" ]]; then
    echo ""
    printf '%b\n' "  ${BOLD}Doctor${RESET}"
    echo ""
  fi

  # ════════════════════════════════════════════════
  # Category 1: Platform & Tools
  # ════════════════════════════════════════════════
  _doc_cat_platform() {
    # OS + arch
    _doc_pass "OS: ${MUSTER_OS} ${MUSTER_ARCH}"

    # Docker
    if [[ "$MUSTER_HAS_DOCKER" == "true" ]]; then
      if docker info &>/dev/null; then
        _doc_pass "Docker installed and running"
      else
        _doc_warn "Docker installed but daemon not running$(_dsc=$(_hints_docker_start_cmd); [[ -n "$_dsc" ]] && printf ' — start it: %s' "$_dsc")"
      fi
    elif [[ "$_needs_docker" == "true" ]]; then
      _doc_fail "Docker not found (required by hooks)"
    else
      _doc_pass "Docker not needed"
    fi

    # Docker Compose
    if [[ "$_needs_compose" == "true" ]]; then
      if docker compose version &>/dev/null 2>&1; then
        _doc_pass "Docker Compose available"
      elif command -v docker-compose &>/dev/null; then
        _doc_pass "Docker Compose (standalone) available"
      else
        _doc_fail "Docker Compose not found (required by hooks)"
      fi
    fi

    # kubectl
    if [[ "$MUSTER_HAS_KUBECTL" == "true" ]]; then
      _doc_pass "kubectl installed"
    elif [[ "$_needs_kubectl" == "true" ]]; then
      _doc_fail "kubectl not found (required by hooks)"
    fi

    # jq
    if [[ "$MUSTER_HAS_JQ" == "true" ]]; then
      _doc_pass "jq available"
    else
      _doc_warn "jq not found (some features unavailable)"
    fi

    # Git
    if has_cmd git; then
      _doc_pass "Git installed"
    else
      _doc_warn "Git not found"
    fi

    # SSH
    if has_cmd ssh; then
      _doc_pass "SSH client available"
    else
      local _has_remotes=false
      while IFS= read -r _svc; do
        [[ -z "$_svc" ]] && continue
        local _re
        _re=$(config_get ".services.${_svc}.remote.enabled" 2>/dev/null)
        [[ "$_re" == "true" ]] && _has_remotes=true
      done <<< "$services"
      if [[ "$_has_remotes" == "true" ]]; then
        _doc_fail "SSH not found (required for remote deploys)"
      fi
    fi
  }

  _doc_run_category "Platform & Tools" "Checking platform & tools..." _doc_cat_platform

  # ════════════════════════════════════════════════
  # Category 2: Configuration
  # ════════════════════════════════════════════════
  _doc_cat_config() {
    # Config file valid
    if [[ -f "$CONFIG_FILE" ]]; then
      local _json_valid=false
      if has_cmd jq; then
        jq '.' "$CONFIG_FILE" &>/dev/null && _json_valid=true
      elif has_cmd python3; then
        python3 -c "import json; json.load(open('$CONFIG_FILE'))" &>/dev/null && _json_valid=true
      else
        _json_valid=true
      fi
      local _config_name
      _config_name="$(basename "$CONFIG_FILE")"
      if [[ "$_json_valid" == "true" ]]; then
        _doc_pass "${_config_name} valid JSON"
      else
        _doc_fail "${_config_name} has invalid JSON"
      fi
    else
      _doc_fail "Config file not found"
    fi

    # Hooks directory
    if [[ -d "$hooks_dir" ]]; then
      _doc_pass ".muster/hooks/ directory exists"
    else
      _doc_fail ".muster/hooks/ directory missing"
    fi

    # Service count
    local _svc_count=0
    while IFS= read -r _svc; do
      [[ -z "$_svc" ]] && continue
      _svc_count=$(( _svc_count + 1 ))
    done <<< "$services"
    _doc_pass "${_svc_count} services configured"

    # Per-service hook checks
    local _missing_dirs=0 _missing_hooks=0 _not_exec=0 _fixed_exec=0
    local _justfile_count=0 _justfile_no_just=0
    local _expected="deploy.sh health.sh rollback.sh logs.sh cleanup.sh"
    while IFS= read -r _svc; do
      [[ -z "$_svc" ]] && continue
      local _shd="${hooks_dir}/${_svc}"
      if [[ ! -d "$_shd" ]]; then
        _missing_dirs=$(( _missing_dirs + 1 ))
        continue
      fi
      # Check for justfile
      local _has_justfile=false
      if [[ -f "${_shd}/justfile" ]]; then
        _has_justfile=true
        _justfile_count=$(( _justfile_count + 1 ))
        if ! has_cmd just; then
          _justfile_no_just=$(( _justfile_no_just + 1 ))
        fi
      fi
      for _h in $_expected; do
        local _hp="${_shd}/${_h}"
        if [[ ! -f "$_hp" ]]; then
          # Skip missing .sh if justfile has the recipe
          if [[ "$_has_justfile" == "true" ]]; then
            continue
          fi
          _missing_hooks=$(( _missing_hooks + 1 ))
        elif [[ ! -x "$_hp" ]]; then
          if [[ "$fix" == "true" ]]; then
            chmod +x "$_hp"
            _fixed_exec=$(( _fixed_exec + 1 ))
          else
            _not_exec=$(( _not_exec + 1 ))
          fi
        fi
      done
    done <<< "$services"

    if (( _missing_dirs > 0 )); then
      _doc_fail "${_missing_dirs} service(s) missing hooks directory"
    fi
    if (( _missing_hooks > 0 )); then
      _doc_warn "${_missing_hooks} hook script(s) missing"
    fi
    if (( _not_exec > 0 )); then
      _doc_fail "${_not_exec} hook scripts not executable (--fix)" "chmod +x the hook scripts"
    elif (( _fixed_exec > 0 )); then
      _doc_pass "Fixed ${_fixed_exec} hook scripts (chmod +x)"
    elif (( _missing_dirs == 0 && _missing_hooks == 0 )); then
      _doc_pass "All hook scripts present and executable"
    fi

    # Hook integrity (manifest verification)
    source "$MUSTER_ROOT/lib/core/hook_security.sh"
    local _manifest_file
    _manifest_file=$(_hook_manifest_path "$project_dir")
    if [[ -f "$_manifest_file" ]]; then
      # Manifest signature check
      _hook_manifest_verify_sig "$_manifest_file"
      local _sig_rc=$?
      if [[ "$_sig_rc" == "1" ]]; then
        _doc_fail "Hooks manifest signature invalid (possible tampering)"
      elif [[ "$_sig_rc" == "0" ]]; then
        _doc_pass "Hooks manifest signature valid"
      fi

      # Hook integrity check
      local _tampered=0 _untracked=0
      local _sd
      for _sd in "${hooks_dir}"/*/; do
        [[ ! -d "$_sd" ]] && continue
        local _sv
        _sv=$(basename "$_sd")
        [[ "$_sv" == "logs" || "$_sv" == "pids" ]] && continue
        local _hf
        for _hf in "${_sd}"*.sh "${_sd}"justfile; do
          [[ ! -f "$_hf" ]] && continue
          _hook_manifest_verify "$_hf" "$project_dir"
          case $? in
            1) _tampered=$(( _tampered + 1 )) ;;
            2) _untracked=$(( _untracked + 1 )) ;;
          esac
        done
      done
      if (( _tampered > 0 )); then
        _doc_fail "${_tampered} hook(s) tampered (run 'muster hooks approve' to re-sign)"
      elif (( _untracked > 0 )); then
        _doc_warn "${_untracked} hook(s) not in manifest"
      else
        _doc_pass "All hooks pass integrity check"
      fi

      # Config file integrity
      _config_integrity_check "$project_dir"
      local _cfg_rc=$?
      if [[ "$_cfg_rc" == "1" ]]; then
        _doc_fail "Config file tampered (run 'muster hooks approve' to re-sign)"
      elif [[ "$_cfg_rc" == "0" ]]; then
        _doc_pass "Config file passes integrity check"
      fi

      # .env integrity
      if [[ -f "${project_dir}/.env" ]]; then
        _env_integrity_check "$project_dir"
        local _env_rc=$?
        if [[ "$_env_rc" == "1" ]]; then
          _doc_warn ".env file modified since last approve (run 'muster hooks approve')"
        elif [[ "$_env_rc" == "0" ]]; then
          _doc_pass ".env file passes integrity check"
        fi
      fi
    else
      _doc_warn "Hooks not approved on this machine (review them, then run 'muster hooks approve')"
    fi

    # Justfile checks
    if (( _justfile_count > 0 )); then
      if (( _justfile_no_just > 0 )); then
        _doc_warn "${_justfile_no_just} service(s) have justfile but 'just' is not installed"
        _doc_detail "Install: https://just.systems"
      else
        _doc_pass "${_justfile_count} service(s) using justfile hooks"
      fi
    fi

    # Deploy order check
    if has_cmd jq; then
      local _deploy_order
      _deploy_order=$(jq -r '.deploy_order // [] | .[]' "$CONFIG_FILE" 2>/dev/null)
      if [[ -n "$_deploy_order" ]]; then
        local _order_missing=0
        while IFS= read -r _svc; do
          [[ -z "$_svc" ]] && continue
          local _in_order=false
          while IFS= read -r _os; do
            [[ "$_os" == "$_svc" ]] && _in_order=true
          done <<< "$_deploy_order"
          if [[ "$_in_order" == "false" ]]; then
            local _skip
            _skip=$(config_get ".services.${_svc}.skip_deploy" 2>/dev/null)
            if [[ "$_skip" != "true" ]]; then
              _order_missing=$(( _order_missing + 1 ))
            fi
          fi
        done <<< "$services"
        if (( _order_missing > 0 )); then
          _doc_warn "${_order_missing} service(s) not in deploy_order"
        else
          _doc_pass "Deploy order matches configured services"
        fi
      fi
    fi

    # Health check configuration
    local _health_on=0 _health_off=0 _health_no_type=0
    while IFS= read -r _svc; do
      [[ -z "$_svc" ]] && continue
      local _he
      _he=$(config_get ".services.${_svc}.health.enabled" 2>/dev/null)
      if [[ "$_he" == "false" ]]; then
        _health_off=$(( _health_off + 1 ))
      else
        _health_on=$(( _health_on + 1 ))
        local _ht
        _ht=$(config_get ".services.${_svc}.health.type" 2>/dev/null)
        if [[ -z "$_ht" || "$_ht" == "null" ]]; then
          _health_no_type=$(( _health_no_type + 1 ))
        fi
      fi
    done <<< "$services"
    if (( _health_off > 0 && _health_on == 0 )); then
      _doc_warn "Health checks disabled for all ${_health_off} services"
    elif (( _health_off > 0 )); then
      _doc_warn "Health checks disabled for ${_health_off} service(s)"
    else
      _doc_pass "Health checks enabled for all services"
    fi
    if (( _health_no_type > 0 )); then
      _doc_warn "${_health_no_type} service(s) have no health check type set"
    fi

    # .env file
    local _env_file="${project_dir}/.env"
    if [[ -f "$_env_file" ]]; then
      local _env_count=0
      while IFS= read -r _line; do
        [[ -z "$_line" ]] && continue
        [[ "$_line" =~ ^[[:space:]]*# ]] && continue
        if [[ "$_line" =~ ^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*= ]]; then
          _env_count=$(( _env_count + 1 ))
        fi
      done < "$_env_file"
      _doc_pass ".env file found (${_env_count} vars)"
    else
      _doc_pass "No .env file (optional)"
    fi
  }

  _doc_run_category "Configuration" "Validating configuration..." _doc_cat_config

  # ════════════════════════════════════════════════
  # Category 3: Stack Readiness
  # ════════════════════════════════════════════════
  # Blue-green / canary prerequisites: RBAC for what the rollout engine
  # touches, the traffic Service, rollouts left paused, HPA vs replica canary.
  _doc_strategy_checks() {
    local _svcs="$1" _s
    has_cmd jq || return 0
    source "$MUSTER_ROOT/lib/core/rollout_k8s.sh"
    while IFS= read -r _s; do
      [[ -z "$_s" ]] && continue
      _rollout_is_progressive "$_s" || continue
      remote_is_enabled "$_s" && continue
      _ro_ctx "$_s" || continue
      local _missing="" _vr
      for _vr in "get configmaps" "create configmaps" "patch configmaps" "get services" "patch services" \
                 "create deployments" "patch deployments" "get replicasets" "get pods"; do
        if [[ "$(k8s_kc_run "$_s" kubectl auth can-i ${_vr} -n "$_RO_NS" 2>/dev/null)" != "yes" ]]; then
          _missing="${_missing}${_missing:+, }${_vr}"
        fi
      done
      if [[ -n "$_missing" ]]; then
        _doc_fail "${_s} (${_RO_TYPE}): kubectl can't ${_missing} in ${_RO_NS} — the rollout engine needs them"
        continue
      fi
      if ! k8s_kc_run "$_s" kubectl get service "$_RO_KSVC" -n "$_RO_NS" &>/dev/null; then
        if [[ "$_RO_TYPE" == "blue-green" ]]; then
          _doc_fail "${_s} (blue-green): Service ${_RO_KSVC} not found in ${_RO_NS} — set k8s.service in muster.json"
          continue
        fi
        _doc_warn "${_s} (canary): Service ${_RO_KSVC} not found in ${_RO_NS} (set k8s.service if it has another name)"
      fi
      if [[ "$_RO_TYPE" == "canary" ]]; then
        local _hpa
        _hpa=$(k8s_kc_run "$_s" kubectl get hpa -n "$_RO_NS" -o json 2>/dev/null | jq -r --arg d "$_RO_DEPLOY" \
          '[.items[]? | select(.spec.scaleTargetRef.name == $d)] | length' 2>/dev/null)
        [[ "$_hpa" =~ ^[1-9] ]] && _doc_warn "${_s} (canary): an HPA scales ${_RO_DEPLOY} — replica-ratio weights will drift while it rescales"
      fi
      if _ro_state_load && _ro_state_active; then
        _doc_warn "${_s}: ${_RO_TYPE} rollout $(_ro_st state) at $(_ro_st weight)% — muster promote ${_s} or muster abort ${_s}"
      else
        _doc_pass "${_s}: ${_RO_TYPE} prerequisites OK (RBAC, Service ${_RO_KSVC})"
      fi
    done <<< "$_svcs"
  }

  _doc_cat_stack() {
    local _has_checks=false

    # Docker stack checks
    if [[ "$_needs_docker" == "true" && "$MUSTER_HAS_DOCKER" == "true" ]]; then
      _has_checks=true
      # Docker daemon
      if docker info &>/dev/null; then
        _doc_pass "Docker daemon responding"

        # Check for Dockerfiles
        local _missing_df=0
        while IFS= read -r _svc; do
          [[ -z "$_svc" ]] && continue
          local _deploy_hook="${hooks_dir}/${_svc}/deploy.sh"
          [[ -f "$_deploy_hook" ]] || continue
          if grep -q 'docker build' "$_deploy_hook" 2>/dev/null; then
            # Extract Dockerfile path from hook
            local _df_path=""
            _df_path=$(grep 'docker build' "$_deploy_hook" 2>/dev/null | grep -o '\-f [^ "]*' | head -1 | sed 's/-f //')
            if [[ -z "$_df_path" ]]; then
              _df_path=$(grep 'docker build' "$_deploy_hook" 2>/dev/null | grep -o "\-f '[^']*'" | head -1 | sed "s/-f '//;s/'$//")
            fi
            [[ -z "$_df_path" ]] && _df_path="Dockerfile"

            # Resolve relative to project dir
            if [[ "$_df_path" != /* ]]; then
              _df_path="${project_dir}/${_df_path}"
            fi
            if [[ ! -f "$_df_path" ]]; then
              _missing_df=$(( _missing_df + 1 ))
              _doc_fail "Dockerfile missing for ${_svc}: ${_df_path##*/}"
            fi
          fi
        done <<< "$services"
        if (( _missing_df == 0 )); then
          _doc_pass "All Dockerfiles found"
        fi
      else
        local _dsc
        _dsc=$(_hints_docker_start_cmd)
        _doc_fail "Docker daemon not responding${_dsc:+ — start it: ${_dsc} (--fix)}"
      fi
    fi

    # Docker Compose checks
    if [[ "$_needs_compose" == "true" ]]; then
      _has_checks=true
      local _compose_file=""
      [[ -f "${project_dir}/docker-compose.yml" ]] && _compose_file="${project_dir}/docker-compose.yml"
      [[ -z "$_compose_file" && -f "${project_dir}/docker-compose.yaml" ]] && _compose_file="${project_dir}/docker-compose.yaml"
      [[ -z "$_compose_file" && -f "${project_dir}/compose.yml" ]] && _compose_file="${project_dir}/compose.yml"
      [[ -z "$_compose_file" && -f "${project_dir}/compose.yaml" ]] && _compose_file="${project_dir}/compose.yaml"

      if [[ -n "$_compose_file" ]]; then
        _doc_pass "Compose file found: $(basename "$_compose_file")"
      else
        _doc_warn "No docker-compose.yml found"
      fi
    fi

    # Kubernetes checks
    if [[ "$_needs_kubectl" == "true" && "$MUSTER_HAS_KUBECTL" == "true" ]]; then
      _has_checks=true

      # Project kubeconfig: top-level k8s.kubeconfig, else the first service
      # that sets one (per-service checks below use each service's own)
      local _dkc _dsvc
      _dkc=$(k8s_kubeconfig_for_service "")
      if [[ -z "$_dkc" ]]; then
        while IFS= read -r _dsvc; do
          [[ -z "$_dsvc" ]] && continue
          _dkc=$(k8s_kubeconfig_for_service "$_dsvc")
          [[ -n "$_dkc" ]] && break
        done <<< "$services"
      fi
      _doc_kubectl() {
        if [[ -n "$_dkc" ]]; then
          ( export KUBECONFIG="$_dkc"; kubectl "$@" )
        else
          kubectl "$@"
        fi
      }
      [[ -n "$_dkc" ]] && _doc_pass "kubeconfig (muster.json): ${_dkc}"

      # Context
      local _kctx _kerr=""
      _kctx=$(_doc_kubectl config current-context 2>/dev/null)
      if [[ -n "$_kctx" ]]; then
        _doc_pass "K8s context: ${_kctx}"
      else
        _kerr=$(_doc_kubectl config current-context 2>&1 >/dev/null)
        if hints_match_text "$_kerr" "" "" && [[ "$HINT_ID" == "k8s_kubeconfig_permission" ]]; then
          _doc_fail "${HINT_TITLE} ${HINT_TRY}"
        else
          _doc_fail "No Kubernetes context set"
        fi
      fi

      # Cluster reachable
      if _doc_kubectl cluster-info &>/dev/null; then
        _doc_pass "K8s cluster reachable"

        # Namespace checks
        local _ns_checked=""
        while IFS= read -r _svc; do
          [[ -z "$_svc" ]] && continue
          local _ns
          _ns=$(config_get ".services.${_svc}.k8s.namespace" 2>/dev/null)
          [[ -z "$_ns" || "$_ns" == "null" ]] && continue
          # Skip if already checked this namespace
          case " $_ns_checked " in *" $_ns "*) continue ;; esac
          _ns_checked="${_ns_checked} ${_ns}"

          if k8s_kc_run "$_svc" kubectl get namespace "$_ns" &>/dev/null; then
            _doc_pass "Namespace exists: ${_ns}"
          else
            _doc_fail "Namespace not found: ${_ns} — create it: kubectl create namespace ${_ns} (--fix)"
          fi
        done <<< "$services"

        # Deployment checks
        local _deploy_found=0 _deploy_missing=0
        while IFS= read -r _svc; do
          [[ -z "$_svc" ]] && continue
          local _dep _ns
          _dep=$(config_get ".services.${_svc}.k8s.deployment" 2>/dev/null)
          _ns=$(config_get ".services.${_svc}.k8s.namespace" 2>/dev/null)
          [[ -z "$_dep" || "$_dep" == "null" ]] && continue
          [[ -z "$_ns" || "$_ns" == "null" ]] && _ns="default"

          if k8s_kc_run "$_svc" kubectl get deployment "$_dep" -n "$_ns" &>/dev/null; then
            _deploy_found=$(( _deploy_found + 1 ))
          else
            _deploy_missing=$(( _deploy_missing + 1 ))
            _doc_warn "Deployment not found: ${_dep} (ns: ${_ns})"
          fi
        done <<< "$services"
        if (( _deploy_found > 0 && _deploy_missing == 0 )); then
          _doc_pass "All ${_deploy_found} K8s deployment(s) found"
        fi
        _doc_strategy_checks "$services"
      else
        _doc_fail "K8s cluster not reachable"
      fi
    fi

    if [[ "$_has_checks" == "false" ]]; then
      _doc_pass "No stack-specific checks needed"
    fi
  }

  _doc_run_category "Stack Readiness" "Checking stack readiness..." _doc_cat_stack

  # ════════════════════════════════════════════════
  # Category 4: Connectivity
  # ════════════════════════════════════════════════
  _doc_cat_connectivity() {
    local _has_checks=false

    # Remote service SSH checks
    while IFS= read -r _svc; do
      [[ -z "$_svc" ]] && continue
      local _re
      _re=$(config_get ".services.${_svc}.remote.enabled" 2>/dev/null)
      [[ "$_re" != "true" ]] && continue
      _has_checks=true

      local _rh _ru _rp _ri
      _rh=$(config_get ".services.${_svc}.remote.host" 2>/dev/null)
      _ru=$(config_get ".services.${_svc}.remote.user" 2>/dev/null)
      _rp=$(config_get ".services.${_svc}.remote.port" 2>/dev/null)
      _ri=$(config_get ".services.${_svc}.remote.identity_file" 2>/dev/null)
      [[ -z "$_rp" || "$_rp" == "null" ]] && _rp="22"
      [[ "$_ri" == "null" ]] && _ri=""

      # Check identity file exists
      if [[ -n "$_ri" ]]; then
        local _ri_expanded="${_ri/#\~/$HOME}"
        if [[ -f "$_ri_expanded" ]]; then
          _doc_pass "SSH key exists: ${_svc} (${_ri})"
        else
          _doc_fail "SSH key not found: ${_svc} (${_ri})"
        fi
      fi

      # SSH connectivity
      local _sopts="-o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o BatchMode=yes"
      [[ -n "$_ri" ]] && _sopts="${_sopts} -i ${_ri/#\~/$HOME}"
      [[ "$_rp" != "22" ]] && _sopts="${_sopts} -p ${_rp}"

      if ssh -n $_sopts "${_ru}@${_rh}" "echo ok" &>/dev/null; then
        _doc_pass "SSH reachable: ${_svc} (${_ru}@${_rh})"
      else
        _doc_fail "SSH unreachable: ${_svc} (${_ru}@${_rh})"
      fi
    done <<< "$services"

    # Fleet connectivity (remotes.json or fleet dirs)
    local _fleet_cfg="${project_dir}/remotes.json"
    local _has_fleet_cfg=false
    [[ -f "$_fleet_cfg" ]] && _has_fleet_cfg=true
    fleet_cfg_has_any 2>/dev/null && _has_fleet_cfg=true

    if [[ "$_has_fleet_cfg" == "true" ]] && has_cmd jq; then
      local _fleet_machines=""
      if fleet_cfg_has_any 2>/dev/null; then
        _fleet_machines=$(fleet_machines 2>/dev/null)
      elif [[ -f "$_fleet_cfg" ]]; then
        _fleet_machines=$(jq -r '.machines | keys[]' "$_fleet_cfg" 2>/dev/null)
      fi
      if [[ -n "$_fleet_machines" ]]; then
        _has_checks=true
        source "$MUSTER_ROOT/lib/core/fleet.sh"
        if [[ -f "$_fleet_cfg" ]]; then
          # shellcheck disable=SC2034
          FLEET_CONFIG_FILE="$_fleet_cfg"
        else
          # shellcheck disable=SC2034
          FLEET_CONFIG_FILE="__fleet_dirs__"
        fi

        local _fleet_ok=0 _fleet_fail=0 _fleet_total=0 _fleet_root=0
        while IFS= read -r _fm; do
          [[ -z "$_fm" ]] && continue
          _fleet_total=$(( _fleet_total + 1 ))
          if fleet_check "$_fm" 2>/dev/null; then
            _fleet_ok=$(( _fleet_ok + 1 ))
            # Non-root check (SSH only; cloud agents can't run `id`)
            local _uid=""
            _fleet_load_machine "$_fm" 2>/dev/null || true
            [[ "${_FM_TRANSPORT:-ssh}" != "cloud" ]] && \
              _uid=$(fleet_exec "$_fm" "id -u" 2>/dev/null | tr -d '[:space:]')
            if [[ "$_uid" == "0" ]]; then
              _fleet_root=$(( _fleet_root + 1 ))
              _doc_warn "Fleet: ${_fm} running as root"
              _doc_detail "Consider: muster fleet setup-user ${_fm}"
            fi
          else
            _fleet_fail=$(( _fleet_fail + 1 ))
            _doc_fail "Fleet machine unreachable: ${_fm}"
          fi
        done <<< "$_fleet_machines"

        if (( _fleet_fail == 0 )); then
          _doc_pass "Fleet: all ${_fleet_ok} machine(s) reachable"
        elif (( _fleet_ok > 0 )); then
          _doc_warn "Fleet: ${_fleet_ok}/${_fleet_total} reachable"
        fi

        # Fleet agent checks
        local _agent_ok=0 _agent_stale=0 _agent_stopped=0 _agent_total=0
        while IFS= read -r _am; do
          [[ -z "$_am" ]] && continue
          local _ai
          _ai="false"
          if fleet_cfg_find_project "$_am" 2>/dev/null; then
            local _doc_pdir
            _doc_pdir="$(fleet_cfg_project_dir "$_FP_FLEET" "$_FP_GROUP" "$_FP_PROJECT")"
            _ai=$(jq -r '.agent_installed // false' "${_doc_pdir}/project.json" 2>/dev/null)
          elif [[ -f "$_fleet_cfg" ]]; then
            _ai=$(jq -r --arg n "$_am" '.machines[$n].agent_installed // false' "$_fleet_cfg" 2>/dev/null)
          fi
          [[ "$_ai" != "true" ]] && continue
          _agent_total=$(( _agent_total + 1 ))

          # Check PID (SSH only)
          _fleet_load_machine "$_am" 2>/dev/null || true
          if [[ "${_FM_TRANSPORT:-ssh}" == "cloud" ]]; then
            _agent_total=$(( _agent_total - 1 ))
            continue
          fi
          local _apid
          _apid=$(fleet_exec "$_am" "cat ~/.muster/agent/agent.pid 2>/dev/null && kill -0 \$(cat ~/.muster/agent/agent.pid 2>/dev/null) 2>/dev/null && echo ok" 2>/dev/null)
          if [[ "$_apid" != *"ok"* ]]; then
            _agent_stopped=$(( _agent_stopped + 1 ))
            _doc_warn "Fleet agent stopped: ${_am}"
          else
            _agent_ok=$(( _agent_ok + 1 ))
          fi
        done <<< "$_fleet_machines"

        if (( _agent_total > 0 )); then
          if (( _agent_stopped == 0 )); then
            _doc_pass "Fleet agents: all ${_agent_ok} running"
          else
            _doc_warn "Fleet agents: ${_agent_stopped}/${_agent_total} stopped"
          fi
        fi
      fi
    fi

    if [[ "$_has_checks" == "false" ]]; then
      _doc_pass "No remote connections configured"
    fi

    # App file integrity
    if [[ -f "${MUSTER_ROOT}/.muster.manifest" ]]; then
      source "$MUSTER_ROOT/lib/core/payload_sign.sh"
      source "$MUSTER_ROOT/lib/core/app_verify.sh"
      if _app_verify_full >/dev/null 2>&1; then
        _doc_pass "App integrity: all files verified"
      else
        _doc_warn "App integrity: files modified"
        _doc_detail "Run 'muster verify' for details"
        if [[ "$fix" == "true" ]]; then
          _app_manifest_generate
          _doc_detail "Manifest regenerated (re-sign with 'make manifest-sign')"
        fi
      fi
    else
      _doc_pass "App integrity: no manifest (development install)"
    fi
  }

  _doc_run_category "Connectivity" "Checking connectivity..." _doc_cat_connectivity

  # ════════════════════════════════════════════════
  # Category 5: Health & Runtime
  # ════════════════════════════════════════════════
  _doc_cat_health() {
    local _checked=0

    while IFS= read -r _svc; do
      [[ -z "$_svc" ]] && continue
      local _he
      _he=$(config_get ".services.${_svc}.health.enabled" 2>/dev/null)
      [[ "$_he" == "false" ]] && continue

      local _ht _hp _hep _hto _name
      _ht=$(config_get ".services.${_svc}.health.type" 2>/dev/null)
      _hp=$(config_get ".services.${_svc}.health.port" 2>/dev/null)
      _hep=$(config_get ".services.${_svc}.health.endpoint" 2>/dev/null)
      _hto=$(config_get ".services.${_svc}.health.timeout" 2>/dev/null)
      _name=$(config_get ".services.${_svc}.name" 2>/dev/null)
      [[ -z "$_name" || "$_name" == "null" ]] && _name="$_svc"
      [[ -z "$_hto" || "$_hto" == "null" ]] && _hto="10"

      # Timeout validation
      case "$_hto" in
        *[!0-9]*) ;;
        *)
          if (( _hto < 2 )); then
            _doc_warn "${_name}: health timeout very low (${_hto}s)"
          elif (( _hto > 60 )); then
            _doc_warn "${_name}: health timeout very high (${_hto}s)"
          fi
          ;;
      esac

      # Health script exists
      local _health_hook="${hooks_dir}/${_svc}/health.sh"
      if [[ ! -x "$_health_hook" ]]; then
        _doc_warn "${_name}: health script missing or not executable"
        continue
      fi

      _checked=$(( _checked + 1 ))

      # Try running actual health check (3s timeout to avoid blocking)
      case "$_ht" in
        http)
          if [[ -n "$_hp" && "$_hp" != "null" ]]; then
            local _url="http://localhost:${_hp}${_hep:-/}"
            if has_cmd curl; then
              if curl -sf -o /dev/null --max-time 3 "$_url" 2>/dev/null; then
                _doc_pass "${_name}: HTTP health OK (${_url})"
              else
                _doc_warn "${_name}: HTTP health unreachable (${_url})"
              fi
            else
              _doc_pass "${_name}: HTTP health configured (port ${_hp})"
            fi
          fi
          ;;
        tcp)
          if [[ -n "$_hp" && "$_hp" != "null" ]]; then
            if (echo >/dev/tcp/localhost/"$_hp") 2>/dev/null; then
              _doc_pass "${_name}: TCP port ${_hp} open"
            else
              _doc_warn "${_name}: TCP port ${_hp} not responding"
            fi
          fi
          ;;
        command)
          if "$_health_hook" &>/dev/null; then
            _doc_pass "${_name}: health command OK"
          else
            _doc_warn "${_name}: health command failed"
          fi
          ;;
        *)
          if [[ -n "$_ht" && "$_ht" != "null" ]]; then
            _doc_pass "${_name}: health check configured (${_ht})"
          fi
          ;;
      esac
    done <<< "$services"

    if (( _checked == 0 )); then
      _doc_pass "No active health checks to validate"
    fi
  }

  _doc_run_category "Health & Runtime" "Checking health endpoints..." _doc_cat_health

  # ════════════════════════════════════════════════
  # Category 6: Storage & Maintenance
  # ════════════════════════════════════════════════
  _doc_cat_storage() {
    # Logs directory
    local _log_dir="${project_dir}/.muster/logs"
    if [[ -d "$_log_dir" ]]; then
      if [[ -w "$_log_dir" ]]; then
        _doc_pass ".muster/logs/ exists and writable"
      else
        _doc_fail ".muster/logs/ not writable"
      fi
    else
      _doc_warn ".muster/logs/ directory missing"
    fi

    # Stale PID files
    local _pids_dir="${project_dir}/.muster/pids"
    if [[ -d "$_pids_dir" ]]; then
      local _stale_pids=0 _removed_pids=0
      for _pid_file in "$_pids_dir"/*.pid; do
        [[ -f "$_pid_file" ]] || continue
        local _stored_pid
        _stored_pid=$(cat "$_pid_file" 2>/dev/null)
        if [[ -n "$_stored_pid" ]] && ! kill -0 "$_stored_pid" 2>/dev/null; then
          if [[ "$fix" == "true" ]]; then
            rm -f "$_pid_file"
            _removed_pids=$(( _removed_pids + 1 ))
          else
            _stale_pids=$(( _stale_pids + 1 ))
          fi
        fi
      done
      if (( _removed_pids > 0 )); then
        _doc_pass "Removed ${_removed_pids} stale PID files"
      elif (( _stale_pids > 0 )); then
        _doc_warn "${_stale_pids} stale PID files (--fix to remove)" "remove PID files of processes that are no longer running"
      else
        _doc_pass "No stale PID files"
      fi
    else
      _doc_pass "No stale PID files"
    fi

    # Old log retention
    local _retention
    _retention=$(global_config_get "log_retention_days" 2>/dev/null)
    case "$_retention" in ''|*[!0-9]*) _retention=7 ;; esac

    if [[ -d "$_log_dir" ]]; then
      local _old_logs _find_tmp="/tmp/.muster_find_$$"
      ( find "$_log_dir" -name "*.log" -mtime +"$_retention" 2>/dev/null | wc -l | tr -d ' ' > "$_find_tmp" ) &
      local _fp=$!
      ( sleep 10 && kill "$_fp" 2>/dev/null ) &
      local _fkp=$!
      wait "$_fp" 2>/dev/null || true
      kill "$_fkp" 2>/dev/null; wait "$_fkp" 2>/dev/null || true
      _old_logs=$(cat "$_find_tmp" 2>/dev/null)
      rm -f "$_find_tmp"
      case "$_old_logs" in ''|*[!0-9]*) _old_logs=0 ;; esac
      if (( _old_logs > 0 )); then
        if [[ "$fix" == "true" ]]; then
          find "$_log_dir" -name "*.log" -mtime +"$_retention" -delete 2>/dev/null
          _doc_pass "Removed ${_old_logs} old log files (>${_retention} days)"
        else
          _doc_warn "${_old_logs} log files older than ${_retention} days (--fix)" "delete log files older than ${_retention} days"
        fi
      else
        _doc_pass "No old log files"
      fi
    fi

    # Build context overlaps
    _build_context_detect

    if (( ${#_BUILD_CONTEXT_ISSUES[@]} > 0 )); then
      local _bc_count=${#_BUILD_CONTEXT_ISSUES[@]}
      _doc_warn "Build context overlap (${_bc_count} issue$( (( _bc_count > 1 )) && echo s))" "add the nested service directories to .dockerignore"

      if [[ "$_json_mode" == "false" && "$MUSTER_MINIMAL" != "true" ]]; then
        local _bi=0
        while (( _bi < _bc_count )); do
          local _bline="${_BUILD_CONTEXT_ISSUES[$_bi]}"
          local _bparent _bchild _bctx _bdir
          IFS='|' read -r _bparent _bchild _bctx _bdir <<< "$_bline"
          _doc_detail "${_bparent} (${_bctx}) contains ${_bchild} (${_bdir}/)"
          _doc_detail "→ Fix: add '${_bdir}' to .dockerignore"
          _bi=$(( _bi + 1 ))
        done
      fi

      if [[ "$fix" == "true" ]]; then
        local _di_file="${project_dir}/.dockerignore"
        local _fixed_count=0
        local _bi=0
        while (( _bi < _bc_count )); do
          local _bline="${_BUILD_CONTEXT_ISSUES[$_bi]}"
          local _bparent _bchild _bctx _bdir
          IFS='|' read -r _bparent _bchild _bctx _bdir <<< "$_bline"
          if ! _build_context_in_dockerignore "$project_dir" "$_bdir"; then
            printf '%s\n' "$_bdir" >> "$_di_file"
            _fixed_count=$(( _fixed_count + 1 ))
          fi
          _bi=$(( _bi + 1 ))
        done
        if (( _fixed_count > 0 )); then
          _doc_pass "Added ${_fixed_count} to .dockerignore"
        fi
      fi
    else
      _doc_pass "No build context overlaps"
    fi

    # Disk space on project directory (timeout to avoid NFS hangs)
    local _avail_kb=0
    if has_cmd df; then
      local _df_tmp="/tmp/.muster_df_$$"
      ( df -k "$project_dir" 2>/dev/null | tail -1 | awk '{print $4}' > "$_df_tmp" ) &
      local _dp=$!
      ( sleep 5 && kill "$_dp" 2>/dev/null ) &
      local _kp=$!
      wait "$_dp" 2>/dev/null || true
      kill "$_kp" 2>/dev/null; wait "$_kp" 2>/dev/null || true
      _avail_kb=$(cat "$_df_tmp" 2>/dev/null)
      rm -f "$_df_tmp"
      case "$_avail_kb" in ''|*[!0-9]*) _avail_kb=0 ;; esac
      if (( _avail_kb > 0 )); then
        local _avail_mb=$(( _avail_kb / 1024 ))
        if (( _avail_mb < 100 )); then
          _doc_warn "Low disk space: ${_avail_mb}MB available"
        elif (( _avail_mb < 500 )); then
          _doc_pass "Disk space: ${_avail_mb}MB available"
        else
          local _avail_gb=$(( _avail_mb / 1024 ))
          if (( _avail_gb > 0 )); then
            _doc_pass "Disk space: ${_avail_gb}GB available"
          else
            _doc_pass "Disk space: ${_avail_mb}MB available"
          fi
        fi
      fi
    fi

    # .muster/ directory writable
    local _muster_dir="${project_dir}/.muster"
    if [[ -d "$_muster_dir" ]]; then
      if [[ -w "$_muster_dir" ]]; then
        _doc_pass ".muster/ directory writable"
      else
        _doc_fail ".muster/ directory not writable"
      fi
    fi
  }

  _doc_run_category "Storage & Maintenance" "Checking storage & maintenance..." _doc_cat_storage

  # ════════════════════════════════════════════════
  # Category 7: Deploy Readiness (same rules as deploy preflight)
  # ════════════════════════════════════════════════
  local _ready_svcs=() _rs
  while IFS= read -r _rs; do
    [[ -z "$_rs" ]] && continue
    [[ "$(config_get ".services.${_rs}.skip_deploy" 2>/dev/null)" == "true" ]] && continue
    _ready_svcs[${#_ready_svcs[@]}]="$_rs"
  done <<< "$services"

  # Problems found here (and their fixes) — collected in this shell so the
  # fix phase below can use them
  _doc_readiness_collect() {
    _pf_reset
    (( ${#_ready_svcs[@]} == 0 )) && return 0
    _pf_check_ports "$project_dir" "${_ready_svcs[@]}"
    _pf_check_env "$project_dir" "${_ready_svcs[@]}"
    _pf_check_git "$project_dir" "${_ready_svcs[@]}"
    _pf_check_locks "$project_dir"
    local _lock="${project_dir}/.muster/deploy.lock"
    if [[ -f "$_lock" ]]; then
      _deploy_lock_read "$_lock"
      if [[ -z "$_LOCK_PID" ]] || ! kill -0 "$_LOCK_PID" 2>/dev/null; then
        _pf_add block stale_lock "Stale deploy lock from ${_LOCK_USER:-unknown} (PID ${_LOCK_PID:-?}, started ${_LOCK_STARTED:-?}) — that process is gone" \
          "rm -f .muster/deploy.lock" "Remove the stale deploy lock"
      fi
    fi
  }

  _doc_cat_readiness() {
    _doc_readiness_collect
    local _i=0 _found=false
    while (( _i < ${#_PF_SEV[@]} )); do
      _found=true
      local _m="${_PF_MSG[$_i]}"
      [[ -n "${_PF_FIX[$_i]}" ]] && _m="${_m} (--fix)"
      if [[ "${_PF_SEV[$_i]}" == "block" ]]; then _doc_fail "$_m"; else _doc_warn "$_m"; fi
      _i=$(( _i + 1 ))
    done
    if [[ "$_found" == "false" ]]; then
      _doc_pass "Ports free, env vars set, no stale locks"
    fi
  }

  _doc_run_category "Deploy Readiness" "Checking deploy readiness..." _doc_cat_readiness

  # ════════════════════════════════════════════════
  # Category 8: Environment (muster env check; only when a store exists)
  # ════════════════════════════════════════════════
  source "$MUSTER_ROOT/lib/core/env_check.sh"
  _doc_cat_env() {
    local _ec _env _n _i _code _key _msg _fix
    _ec=$(_env_check_json "$project_dir" 2>/dev/null) || {
      _doc_warn "Couldn't run muster env check" "muster env check"
      return 0
    }
    _env=$(printf '%s' "$_ec" | jq -r '.env // "local"')
    _n=$(printf '%s' "$_ec" | jq -r '.errors | length')
    _i=0
    while (( _i < _n )); do
      IFS=$'\x1f' read -r _code _key _msg <<<"$(printf '%s' "$_ec" | jq -r --argjson i "$_i" '.errors[$i] | [.code, (.key // ""), .message] | join("\u001f")')"
      _fix=$(_env_check_fix "$_code" "$_key" "$_env")
      _doc_fail "env ${_env}: ${_msg}"
      [[ -n "$_fix" ]] && _doc_detail "Fix: ${_fix}"
      _i=$(( _i + 1 ))
    done
    while IFS=$'\x1f' read -r _code _msg; do
      [[ -z "$_code" ]] && continue
      _doc_warn "env ${_env}: ${_msg}"
    done < <(printf '%s' "$_ec" | jq -r '.warnings[]? | [.code, .message] | join("\u001f")')
    if [[ "$_n" == "0" ]]; then
      if [[ "$(printf '%s' "$_ec" | jq -r '.decrypted')" == "true" ]]; then
        _doc_pass "env ${_env} is valid (secrets decrypted, MAC verified)"
      else
        _doc_pass "env ${_env} is valid"
      fi
    fi
  }
  if _env_check_present "$project_dir"; then
    _doc_run_category "Environment" "Checking muster env..." _doc_cat_env
  fi

  # ════════════════════════════════════════════════
  # Category 9: Performance (muster insights; once deploys recorded timing)
  # ════════════════════════════════════════════════
  _doc_cat_perf() {
    source "$MUSTER_ROOT/lib/core/perf.sh"
    source "$MUSTER_ROOT/lib/core/insights.sh"
    local _ins _n _timed _top _id _title _save _cmd
    _ins=$(_insights_json "$project_dir" 30 2>/dev/null) || _ins=""
    if [[ -z "$_ins" ]]; then
      _doc_warn "Couldn't read deploy timing (muster insights)"
      return 0
    fi
    _timed=$(printf '%s' "$_ins" | jq -r '.summary.timed // 0')
    _n=$(printf '%s' "$_ins" | jq -r '.suggestions | length')
    if [[ "$_n" != "0" ]]; then
      IFS=$'\x1f' read -r _id _title _save _cmd <<<"$(printf '%s' "$_ins" | jq -r '.suggestions[0]
        | [.id, .title, (.savings_per_month_seconds | tostring), (.fix.command // "")] | join("\u001f")')"
      _doc_warn "Speed-up: ${_title} (~$(_perf_fmt "$_save")/month)" "${_cmd:-muster insights}"
      (( _n > 1 )) && _doc_detail "$(( _n - 1 )) more — muster insights"
      [[ -n "$_cmd" ]] && _doc_detail "Fix: ${_cmd}"
    elif (( _timed >= 3 )); then
      _doc_pass "No speed-ups found in ${_timed} timed deploys (30 days)"
    else
      _doc_pass "Deploy timing: ${_timed} timed deploy(s) so far — suggestions need a few more"
    fi
  }
  if grep -q '"phases":' "${project_dir}/.muster/logs/deploy-events.log" 2>/dev/null && has_cmd jq; then
    _doc_run_category "Performance" "Checking deploy performance..." _doc_cat_perf
  fi

  if [[ "$_json_mode" == "false" && "$MUSTER_MINIMAL" != "true" ]]; then
    _doc_print_groups
  fi

  # ── Rule-based fixes (--fix) ──
  # Safe, local fixes run automatically; anything else (starting Docker,
  # stopping a process, pruning images, creating a namespace) asks first,
  # unless --yes. Without a terminal those are printed, not run.
  if [[ "$fix" == "true" && "$_json_mode" == "false" ]]; then
    local _fx_ids=() _fx_cmds=() _fx_labels=()
    _doc_readiness_collect
    local _fi=0
    while (( _fi < ${#_PF_SEV[@]} )); do
      if [[ -n "${_PF_FIX[$_fi]}" ]]; then
        _fx_ids[${#_fx_ids[@]}]="${_PF_ID[$_fi]}"
        _fx_cmds[${#_fx_cmds[@]}]="${_PF_FIX[$_fi]}"
        _fx_labels[${#_fx_labels[@]}]="${_PF_FIXLABEL[$_fi]}"
      fi
      _fi=$(( _fi + 1 ))
    done
    if [[ "$_needs_docker" == "true" || "$_needs_compose" == "true" ]] && has_cmd docker \
      && ! _run_with_timeout 10 docker info >/dev/null 2>&1; then
      hints_lookup docker_not_running
      if [[ -n "$HINT_FIX_CMD" ]]; then
        _fx_ids[${#_fx_ids[@]}]="docker_not_running"
        _fx_cmds[${#_fx_cmds[@]}]="$HINT_FIX_CMD"
        _fx_labels[${#_fx_labels[@]}]="$HINT_FIX_LABEL"
      fi
    fi
    if [[ "$_needs_kubectl" == "true" ]] && has_cmd kubectl; then
      local _fsvc _fns _fseen=" "
      while IFS= read -r _fsvc; do
        [[ -z "$_fsvc" ]] && continue
        _fns=$(config_get ".services.${_fsvc}.k8s.namespace" 2>/dev/null)
        [[ -z "$_fns" || "$_fns" == "null" || "$_fseen" == *" ${_fns} "* ]] && continue
        _fseen="${_fseen}${_fns} "
        [[ "$_fns" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || continue
        if k8s_kc_run "$_fsvc" _run_with_timeout 8 kubectl get namespace "$_fns" --request-timeout=5s 2>&1 | grep -qi 'not found'; then
          _fx_ids[${#_fx_ids[@]}]="k8s_namespace"
          _fx_cmds[${#_fx_cmds[@]}]="kubectl create namespace ${_fns}"
          _fx_labels[${#_fx_labels[@]}]="Create namespace ${_fns}"
        fi
      done <<< "$services"
    fi

    if (( ${#_fx_ids[@]} > 0 )); then
      [[ "$MUSTER_MINIMAL" != "true" ]] && printf '  %b%bFixes%b\n' "${BOLD}" "${WHITE}" "${RESET}"
      _fi=0
      while (( _fi < ${#_fx_ids[@]} )); do
        HINT_FIX_CMD="${_fx_cmds[$_fi]}" HINT_FIX_LABEL="${_fx_labels[$_fi]}"
        case "${_fx_ids[$_fi]}" in
          hook_not_executable|stale_lock)
            hints_run_fix --yes && _doc_bump pass ;;
          *)
            if [[ "$_fix_yes" == "true" ]]; then
              hints_run_fix --yes || true
            elif [[ -t 0 ]]; then
              printf '  %s\n' "${HINT_FIX_LABEL}"
              hints_run_fix || true
            else
              printf '  %b!%b %s — run: %s (or muster doctor --fix --yes)\n' "${YELLOW}" "${RESET}" "$HINT_FIX_LABEL" "$HINT_FIX_CMD"
            fi ;;
        esac
        _fi=$(( _fi + 1 ))
      done
      echo ""
    fi
  fi

  # ════════════════════════════════════════════════
  # Summary
  # ════════════════════════════════════════════════
  local _p _w _f
  read _p _w _f < "$_DOC_COUNTS"

  if [[ "$_json_mode" == "true" ]]; then
    local _json_checks_str
    _json_checks_str=$(cat "$_JSON_FILE")
    local _fixable_n
    _fixable_n=$(printf '%s' "$_json_checks_str" | grep -o '"fixable":true' | wc -l | tr -d ' ')
    printf '{"pass":%d,"warnings":%d,"failures":%d,"fixable":%d,"checks":[%s]}\n' \
      "$_p" "$_w" "$_f" "${_fixable_n:-0}" "$_json_checks_str"
  elif [[ "$MUSTER_MINIMAL" == "true" ]]; then
    printf '%d passed, %d warnings, %d failures\n' "$_p" "$_w" "$_f"
  else
    local _rule_w=$(( TERM_COLS - 4 ))
    (( _rule_w > 50 )) && _rule_w=50
    (( _rule_w < 10 )) && _rule_w=10
    local _rule
    printf -v _rule '%*s' "$_rule_w" ""
    _rule="${_rule// /─}"
    printf '  %b%s%b\n' "${GRAY}" "$_rule" "${RESET}"
    echo ""

    local _summary="  ${_p} passed"
    if (( _w > 0 )); then
      _summary="${_summary}, ${YELLOW}${_w} warning$( (( _w > 1 )) && echo s)${RESET}"
    fi
    if (( _f > 0 )); then
      _summary="${_summary}, ${RED}${_f} failure$( (( _f > 1 )) && echo s)${RESET}"
    fi
    printf '%b\n' "$_summary"

    if (( _f > 0 || _w > 0 )); then
      if [[ "$fix" == "false" ]]; then
        try_hint "muster doctor --fix   (safe fixes run, the rest ask first)"
      fi
    fi
    echo ""
  fi

  # Cleanup temp files
  rm -f "$_DOC_COUNTS" "$_JSON_FILE" 2>/dev/null
}
