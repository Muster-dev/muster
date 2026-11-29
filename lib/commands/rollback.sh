#!/usr/bin/env bash
# muster/lib/commands/rollback.sh — Rollback last deploy

source "$MUSTER_ROOT/lib/tui/menu.sh"
source "$MUSTER_ROOT/lib/tui/spinner.sh"
source "$MUSTER_ROOT/lib/core/credentials.sh"
source "$MUSTER_ROOT/lib/core/remote.sh"
source "$MUSTER_ROOT/lib/core/k8s_diag.sh"
source "$MUSTER_ROOT/lib/core/hints.sh"
source "$MUSTER_ROOT/lib/core/just_runner.sh"
source "$MUSTER_ROOT/lib/core/hook_security.sh"
source "$MUSTER_ROOT/lib/skills/manager.sh"
source "$MUSTER_ROOT/lib/commands/history.sh"

cmd_rollback() {
  declare -f _activity_begin >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/activity.sh"
  _activity_begin rollback
  local _act_rc=0
  _rollback_main "$@" || _act_rc=$?
  _activity_finish rollback "$_act_rc"
}

_rollback_main() {
  local _approve_hooks=false _json_mode=false _rb_target=""
  [[ "${MUSTER_APPROVE_HOOKS:-}" == "1" || "${MUSTER_APPROVE_HOOKS:-}" == "true" ]] && _approve_hooks=true
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h)
        echo "Usage: muster rollback [--yes] [--json] [service]"
        echo ""
        echo "Roll a service back to its previous deploy. Without a service name, pick"
        echo "one interactively."
        echo ""
        echo "Flags:"
        echo "  --yes    Approve changed/unapproved hooks without review (CI; same as"
        echo "           MUSTER_APPROVE_HOOKS=1)"
        echo "  --json   Stream NDJSON events (start/log/done/health/summary), like"
        echo "           deploy --json; needs a service name and MUSTER_TOKEN"
        echo ""
        echo "Environment:"
        echo "  MUSTER_HEALTH_WAIT=N  --json: seconds to wait for the health check"
        echo "                        after the rollback (default 30)"
        echo ""
        echo "Exit codes: 0 rolled back, 1 rollback failed/aborted or hooks not approved"
        return 0
        ;;
      --yes) _approve_hooks=true; shift ;;
      --json) _json_mode=true; shift ;;
      -*)
        _unknown_flag "$1" rollback
        return 1
        ;;
      *)
        if [[ -n "$_rb_target" ]]; then
          err "Rollback takes one service (got ${_rb_target} and $1)"
          return 1
        fi
        _rb_target="$1"; shift ;;
    esac
  done
  set -- ${_rb_target:+"$_rb_target"}

  load_config

  # Blue-green / canary: abort a rollout in progress, or switch a completed
  # blue-green back to the previous colour — never `rollout undo` the wrong
  # Deployment (docs/rollouts.md).
  if [[ -n "${1:-}" ]]; then
    source "$MUSTER_ROOT/lib/core/rollout_k8s.sh"
    local _ro_mode
    _ro_mode=$(_rollout_rollback_mode "$1" 2>/dev/null)
    if [[ "$_ro_mode" == "abort" || "$_ro_mode" == "bg" ]]; then
      _load_env_file
      source "$MUSTER_ROOT/lib/commands/rollout.sh"
      _rollout_cmd_rollback "$1" "$_ro_mode" "$_json_mode"
      return $?
    fi
  fi

  if [[ "$_json_mode" == "true" ]]; then
    source "$MUSTER_ROOT/lib/commands/rollback_json.sh"
    _rollback_json "${1:-}" "$_approve_hooks"
    return $?
  fi

  _load_env_file

  local target="${1:-}"
  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"

  # Acquire deploy lock (prevents concurrent deploy/rollback)
  if ! _deploy_lock_acquire "$project_dir"; then
    _unload_env_file
    return 1
  fi
  trap '_deploy_lock_release "'"$project_dir"'"; _unload_env_file; cleanup_term' EXIT

  # If no target, let user pick from services that have rollback hooks
  if [[ -z "$target" && ! -t 0 ]]; then
    err "No service given. Usage: muster rollback <service>"
    _deploy_lock_release "$project_dir"
    trap - EXIT
    _unload_env_file
    return 1
  fi
  if [[ -z "$target" ]]; then
    local rollback_services=()
    local services
    services=$(config_services)

    while IFS= read -r svc; do
      [[ -z "$svc" ]] && continue
      local _rb_dir="${project_dir}/.muster/hooks/${svc}"
      if [[ -x "${_rb_dir}/rollback.sh" ]]; then
        rollback_services[${#rollback_services[@]}]="$svc"
      elif _just_available "$_rb_dir" && _just_has_recipe "$_rb_dir" "rollback"; then
        rollback_services[${#rollback_services[@]}]="$svc"
      fi
    done <<< "$services"

    if [[ ${#rollback_services[@]} -eq 0 ]]; then
      err "No services have rollback hooks configured"
      _deploy_lock_release "$project_dir"
      trap - EXIT
      _unload_env_file
      return 1
    fi

    rollback_services[${#rollback_services[@]}]="Back"
    # shellcheck disable=SC2034  # read by menu_select
    MENU_REMEMBER="rollback_service"
    menu_select "Rollback which service?" "${rollback_services[@]}"
    if [[ "$MENU_RESULT" == "Back" || "$MENU_RESULT" == "__back__" ]]; then
      _deploy_lock_release "$project_dir"
      trap - EXIT
      _unload_env_file
      return 2
    fi
    target="$MENU_RESULT"
    # Confirm: say exactly what will run before doing it
    local _rb_where="locally"
    remote_is_enabled "$target" && _rb_where="on $(remote_desc "$target")"
    printf '\n  This runs %b.muster/hooks/%s/rollback.sh%b %s.\n' "${BOLD}" "$target" "${RESET}" "$_rb_where"
    menu_select "Roll back ${target}?" "Roll back ${target}" "Cancel"
    if [[ "$MENU_RESULT" != "Roll back ${target}" ]]; then
      info "Rollback cancelled — nothing ran."
      _deploy_lock_release "$project_dir"
      trap - EXIT
      _unload_env_file
      return 2
    fi
  fi

  local hook="${project_dir}/.muster/hooks/${target}/rollback.sh"
  local _rb_hook_dir="${project_dir}/.muster/hooks/${target}"
  local _use_just=false
  if _just_available "$_rb_hook_dir" && _just_has_recipe "$_rb_hook_dir" "rollback"; then
    _use_just=true
  fi

  if [[ "$_use_just" == "false" && ! -x "$hook" ]]; then
    err "No rollback hook for ${target}"
    _deploy_lock_release "$project_dir"
    trap - EXIT
    _unload_env_file
    return 1
  fi

  # Per-machine hook approval (prompt in a TTY, fail or --yes otherwise)
  local _rb_tty=false
  [[ -t 0 ]] && _rb_tty=true
  if ! _hook_trust_gate "$project_dir" "roll back" "$_rb_tty" "$_approve_hooks" "$target"; then
    _deploy_lock_release "$project_dir"
    trap - EXIT
    _unload_env_file
    return 1
  fi

  local name
  name=$(config_get ".services.${target}.name")

  echo ""
  warn "Rolling back ${name}..."

  local log_dir="${project_dir}/.muster/logs"
  mkdir -p "$log_dir"

  # Gather credentials if configured
  local _cred_env_lines=""
  _cred_env_lines=$(cred_env_for_service "$target")
  if [[ -n "$_cred_env_lines" ]]; then
    while IFS='=' read -r _ck _cv; do
      [[ -z "$_ck" ]] && continue
      export "$_ck=$_cv"
    done <<< "$_cred_env_lines"
  fi

  # Export k8s config as env vars
  local _k8s_env_lines=""
  _k8s_env_lines=$(k8s_env_for_service "$target")
  if [[ -n "$_k8s_env_lines" ]]; then
    while IFS='=' read -r _ek _ev; do
      [[ -z "$_ek" ]] && continue
      export "$_ek=$_ev"
    done <<< "$_k8s_env_lines"
  fi

  # Security gate
  local _rb_check_path="$hook"
  [[ "$_use_just" == "true" ]] && _rb_check_path="${_rb_hook_dir}/justfile"
  if ! _hook_security_check "$_rb_check_path" "$project_dir"; then
    _deploy_lock_release "$project_dir"
    trap - EXIT
    _unload_env_file
    return 1
  fi

  export MUSTER_DEPLOY_STATUS=""
  export MUSTER_SERVICE_NAME="$name"
  run_skill_hooks "pre-rollback" "$target"

  if remote_is_enabled "$target"; then
    info "Rolling back ${name} remotely ($(remote_desc "$target"))"
  fi

  local _rb_timeout
  _rb_timeout=$(config_get ".services.${target}.deploy_timeout" 2>/dev/null)
  [[ "$_rb_timeout" =~ ^[0-9]+$ ]] && (( _rb_timeout > 0 )) || _rb_timeout=120
  local _rb_final_rc=0

  while true; do
    local log_file
    log_file="${log_dir}/${target}-rollback-$(date +%Y%m%d-%H%M%S).log"

    start_spinner "Rolling back ${name}..."
    if remote_is_enabled "$target"; then
      local _all_env="${_cred_env_lines}"
      [[ -n "$_k8s_env_lines" ]] && _all_env="${_all_env}
${_k8s_env_lines}"
      _remote_load_config "$target"
      _remote_build_opts
      if [[ "$_use_just" == "true" ]] && _just_remote_available; then
        _run_with_timeout "$_rb_timeout" _just_remote_run "$target" "rollback" "$_all_env" >> "$log_file" 2>&1
      else
        _run_with_timeout "$_rb_timeout" remote_exec_stdout "$target" "$hook" "$_all_env" >> "$log_file" 2>&1
      fi
    elif [[ "$_use_just" == "true" ]]; then
      _run_with_timeout "$_rb_timeout" just --justfile "${_rb_hook_dir}/justfile" rollback >> "$log_file" 2>&1
    else
      _run_hook_with_timeout "$_rb_timeout" "$hook" >> "$log_file" 2>&1
    fi
    local rc=$?
    stop_spinner

    if (( rc == 0 )); then
      ok "${name} rolled back successfully"
      _history_log_event "$target" "rollback" "ok"
      export MUSTER_DEPLOY_STATUS="success"
      run_skill_hooks "post-rollback" "$target"
      break
    else
      if (( rc == 124 )); then
        err "${name} rollback timed out after ${_rb_timeout}s"
      else
        err "${name} rollback failed (exit code ${rc})"
      fi
      _history_log_event "$target" "rollback" "failed"

      # Show last few lines of log for context
      echo ""
      if [[ -f "$log_file" ]]; then
        tail -5 "$log_file" | while IFS= read -r _line; do
          printf '  %b%s%b\n' "${DIM}" "$_line" "${RESET}"
        done
      fi
      echo ""

      k8s_diagnose_failure "$target"
      hints_show_for_failure "$target" "$log_file" "$rc" "rollback"

      if [[ ! -t 0 ]]; then
        # Non-interactive: no recovery menu — report and fail
        printf '  %bLog: %s%b\n' "${DIM}" "$log_file" "${RESET}"
        export MUSTER_DEPLOY_STATUS="failed"
        run_skill_hooks "post-rollback" "$target"
        _rb_final_rc=1
        break
      fi

      local _rb_opts=("Retry")
      [[ -n "$HINT_FIX_CMD" ]] && _rb_opts[${#_rb_opts[@]}]="Fix: ${HINT_FIX_LABEL}"
      _rb_opts[${#_rb_opts[@]}]="Force cleanup and retry"
      _rb_opts[${#_rb_opts[@]}]="Abort"
      menu_select "Rollback failed. What do you want to do?" "${_rb_opts[@]}"

      case "$MENU_RESULT" in
        "Retry")
          ;; # loop continues
        "Fix: "*)
          hints_run_fix --yes
          ;; # loop continues: retry after the fix
        "Force cleanup and retry")
          local cleanup_hook="${project_dir}/.muster/hooks/${target}/cleanup.sh"
          local _has_cleanup=false
          if [[ -x "$cleanup_hook" ]]; then
            _has_cleanup=true
          elif _just_available "$_rb_hook_dir" && _just_has_recipe "$_rb_hook_dir" "cleanup"; then
            _has_cleanup=true
          fi
          if [[ "$_has_cleanup" == "true" ]]; then
            start_spinner "Running cleanup for ${name}..."
            if remote_is_enabled "$target"; then
              _remote_load_config "$target"
              _remote_build_opts
              if _just_available "$_rb_hook_dir" && _just_has_recipe "$_rb_hook_dir" "cleanup" && _just_remote_available; then
                _run_with_timeout "$_rb_timeout" _just_remote_run "$target" "cleanup" "" >> "${log_dir}/${target}-cleanup-$(date +%Y%m%d-%H%M%S).log" 2>&1
              else
                _run_with_timeout "$_rb_timeout" remote_exec_stdout "$target" "$cleanup_hook" "" >> "${log_dir}/${target}-cleanup-$(date +%Y%m%d-%H%M%S).log" 2>&1
              fi
            elif _just_available "$_rb_hook_dir" && _just_has_recipe "$_rb_hook_dir" "cleanup"; then
              _run_with_timeout "$_rb_timeout" just --justfile "${_rb_hook_dir}/justfile" cleanup >> "${log_dir}/${target}-cleanup-$(date +%Y%m%d-%H%M%S).log" 2>&1
            else
              _run_hook_with_timeout "$_rb_timeout" "$cleanup_hook" >> "${log_dir}/${target}-cleanup-$(date +%Y%m%d-%H%M%S).log" 2>&1
            fi
            stop_spinner
            ok "${name} cleaned up"
          else
            warn "No cleanup hook for ${name}, retrying rollback anyway"
          fi
          ;; # loop continues with rollback retry
        *)
          export MUSTER_DEPLOY_STATUS="failed"
          run_skill_hooks "post-rollback" "$target"
          _rb_final_rc=1
          break
          ;;
      esac
    fi
  done

  # Clean up exported cred vars (local only)
  if [[ -n "$_cred_env_lines" ]] && ! remote_is_enabled "$target"; then
    while IFS='=' read -r _ck _cv; do
      [[ -z "$_ck" ]] && continue
      unset "$_ck"
    done <<< "$_cred_env_lines"
  fi
  # Clean up k8s env vars
  if [[ -n "$_k8s_env_lines" ]]; then
    while IFS='=' read -r _ek _ev; do
      [[ -z "$_ek" ]] && continue
      unset "$_ek"
    done <<< "$_k8s_env_lines"
  fi

  echo ""

  _deploy_lock_release "$project_dir"
  trap - EXIT
  _unload_env_file
  return $_rb_final_rc
}
