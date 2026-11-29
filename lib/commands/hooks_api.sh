#!/usr/bin/env bash
# muster/lib/commands/hooks_api.sh — Machine-readable hook approval
#
#   muster hooks status [--json]              what's approved on this machine
#   muster hooks approve --yes [svc…] [--json] approve without a prompt
#
# Frontends use these instead of reading ~/.muster/trust directly.
# Shapes are documented in docs/ENGINE-API.md.
#
# hooks status runs before every muster-tui deploy, so the per-file work is
# kept free of subshells and external commands: one jq reads the manifest,
# one shasum hashes every file and one grep scans them all for danger.

source "$MUSTER_ROOT/lib/core/engine.sh"
source "$MUSTER_ROOT/lib/core/hook_security.sh"

# Dangerous-pattern descriptions found in a hook file, one per line
# ("line N: description"). Prints nothing when clean or bypassed.
_hooks_api_dangers() {
  _hooks_api_dangers_v "$1"
  local i=0
  while (( i < ${#_HOOKS_API_DANGERS[@]} )); do
    printf '%s\n' "${_HOOKS_API_DANGERS[$i]}"
    i=$(( i + 1 ))
  done
}

# Same, into the _HOOKS_API_DANGERS array. Call directly (not in $(...)).
_HOOKS_API_DANGERS=()
_hooks_api_dangers_v() {
  local f="$1"
  _HOOKS_API_DANGERS=()
  [[ -f "$f" ]] || return 0
  [[ "${MUSTER_HOOK_UNSAFE:-}" == "1" ]] && return 0
  _hook_danger_hits "$f"
  local i=0 hit n pi entry
  while (( i < ${#_HOOK_DANGER_HITS[@]} )); do
    hit="${_HOOK_DANGER_HITS[$i]}"
    i=$(( i + 1 ))
    n="${hit%%|*}"; hit="${hit#*|}"; pi="${hit%%|*}"
    entry="${_HOOK_DANGER_PATTERNS[$pi]}"
    _HOOKS_API_DANGERS[${#_HOOKS_API_DANGERS[@]}]="line ${n}: ${entry##*|}"
  done
}

# Manifest entries and file hashes, read once per command into parallel
# arrays (plain loops over them beat glob matching on one long string):
#   _HOOKS_API_KEYS / _HOOKS_API_SHAS / _HOOKS_API_ATS  manifest entries,
#                                       sorted by key (like jq 'keys')
#   _HOOKS_API_SUM_PATHS / _HOOKS_API_SUM_SHAS           files passed in
_HOOKS_API_KEYS=()
_HOOKS_API_SHAS=()
_HOOKS_API_ATS=()
_HOOKS_API_SUM_PATHS=()
_HOOKS_API_SUM_SHAS=()
# Args: manifest file...
_hooks_api_load() {
  local manifest="$1"; shift
  _HOOKS_API_KEYS=(); _HOOKS_API_SHAS=(); _HOOKS_API_ATS=()
  _HOOKS_API_SUM_PATHS=(); _HOOKS_API_SUM_SHAS=()
  local k s a
  if [[ -f "$manifest" ]] && has_cmd jq; then
    # Fields split on \x1f (not a whitespace IFS, so empty fields survive)
    while IFS=$'\x1f' read -r k s a; do
      [[ -z "$k" ]] && continue
      _HOOKS_API_KEYS[${#_HOOKS_API_KEYS[@]}]="$k"
      _HOOKS_API_SHAS[${#_HOOKS_API_SHAS[@]}]="$s"
      _HOOKS_API_ATS[${#_HOOKS_API_ATS[@]}]="$a"
    done < <(jq -r 'to_entries | sort_by(.key)[]
      | [.key, (if (.value | type) == "object"
                then (.value.sha256 // "" | tostring), (.value.generated_at // "" | tostring)
                else "", "" end)] | join("\u001f")' "$manifest" 2>/dev/null)
  fi
  local f _hl_files=()
  for f in "$@"; do
    [[ -f "$f" ]] && _hl_files[${#_hl_files[@]}]="$f"
  done
  (( ${#_hl_files[@]} > 0 )) || return 0
  local sha
  while IFS= read -r sha; do
    # "<sha>  <path>"; shasum escapes odd names with a leading "\" (those
    # miss the lookup and fall back to hashing that file on its own)
    _HOOKS_API_SUM_PATHS[${#_HOOKS_API_SUM_PATHS[@]}]="${sha#*  }"
    _HOOKS_API_SUM_SHAS[${#_HOOKS_API_SUM_SHAS[@]}]="${sha%%  *}"
  done < <(shasum -a 256 "${_hl_files[@]}" 2>/dev/null)
}

# Manifest value for a key into _HOOKS_API_SHA (sha256) and _HOOKS_API_AT
# (generated_at); both empty when the key isn't in the manifest.
_hooks_api_manifest_get() {
  local key="$1" i=0
  _HOOKS_API_SHA=""
  _HOOKS_API_AT=""
  while (( i < ${#_HOOKS_API_KEYS[@]} )); do
    if [[ "${_HOOKS_API_KEYS[$i]}" == "$key" ]]; then
      _HOOKS_API_SHA="${_HOOKS_API_SHAS[$i]}"
      _HOOKS_API_AT="${_HOOKS_API_ATS[$i]}"
      return 0
    fi
    i=$(( i + 1 ))
  done
}

# Manifest keys, one per line, sorted
_hooks_api_keys() {
  local k
  for k in ${_HOOKS_API_KEYS[@]+"${_HOOKS_API_KEYS[@]}"}; do
    printf '%s\n' "$k"
  done
}

# sha256 of a file into _HOOKS_API_SHA, from the batch when it's there
_HOOKS_API_SHA=""
_hooks_api_sha_v() {
  local path="$1" i=0
  while (( i < ${#_HOOKS_API_SUM_PATHS[@]} )); do
    if [[ "${_HOOKS_API_SUM_PATHS[$i]}" == "$path" ]]; then
      _HOOKS_API_SHA="${_HOOKS_API_SUM_SHAS[$i]}"
      return 0
    fi
    i=$(( i + 1 ))
  done
  _HOOKS_API_SHA=$(shasum -a 256 "$path" 2>/dev/null | cut -d' ' -f1)
}

# Approval state of one manifest key into _HOOKS_API_STATE / _HOOKS_API_AT.
# Call directly (not in $(...)). Args: manifest fresh key path
_HOOKS_API_STATE=""
_HOOKS_API_AT=""
_hooks_api_state() {
  local manifest="$1" fresh="$2" key="$3" path="$4"
  local expected
  _HOOKS_API_STATE="approved"
  _hooks_api_manifest_get "$key"
  expected="$_HOOKS_API_SHA"
  if [[ "$fresh" == "true" ]]; then
    _HOOKS_API_STATE="new"; _HOOKS_API_AT=""
  elif [[ ! -f "$path" ]]; then
    _HOOKS_API_STATE="missing"
  elif [[ -z "$expected" ]]; then
    _HOOKS_API_STATE="new"
  else
    _hooks_api_sha_v "$path"
    [[ "$_HOOKS_API_SHA" != "$expected" ]] && _HOOKS_API_STATE="changed"
  fi
  return 0
}

# One file entry as JSON into _HOOKS_API_ENTRY, for the state
# _hooks_api_state just computed. Call directly (not in $(...)).
# Args: project_dir key path service file [shared(true|false)]
_HOOKS_API_ENTRY=""
_hooks_api_entry() {
  local project_dir="$1" key="$2" path="$3" svc="$4" file="$5" shared="${6:-false}"
  local state="$_HOOKS_API_STATE" approved_at="$_HOOKS_API_AT"
  local rel="${path#"${project_dir}"/}"
  local copy
  copy="${_HOOK_TRUST_DIR}/approved/${key}"
  [[ -f "$copy" ]] || copy=""
  local dangers="[]" i=0
  if [[ "$state" != "missing" && "$key" != _config/* ]] \
    && { [[ "$key" != _shared/* ]] || _hook_shared_is_shell "$key"; }; then
    _hooks_api_dangers_v "$path"
    if (( ${#_HOOKS_API_DANGERS[@]} > 0 )); then
      dangers="["
      while (( i < ${#_HOOKS_API_DANGERS[@]} )); do
        (( i > 0 )) && dangers="${dangers},"
        _json_str_v "${_HOOKS_API_DANGERS[$i]}"
        dangers="${dangers}${_JSON_Q}"
        i=$(( i + 1 ))
      done
      dangers="${dangers}]"
    fi
  fi
  local j_svc j_file j_key j_rel j_at j_copy
  _json_str_v "$svc" null; j_svc="$_JSON_Q"
  _json_str_v "$file"; j_file="$_JSON_Q"
  _json_str_v "$key"; j_key="$_JSON_Q"
  _json_str_v "$rel"; j_rel="$_JSON_Q"
  _json_str_v "$approved_at" null; j_at="$_JSON_Q"
  _json_str_v "$copy" null; j_copy="$_JSON_Q"
  _HOOKS_API_ENTRY="{\"service\":${j_svc},\"file\":${j_file},\"key\":${j_key},\"path\":${j_rel},\"state\":\"${state}\",\"approved_at\":${j_at},\"approved_copy\":${j_copy},\"dangerous\":${dangers},\"shared\":${shared}}"
}

# muster hooks status [--json]
_hooks_cmd_status() {
  local json=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --json) json=true; shift ;;
      -h|--help)
        echo "Usage: muster hooks status [--json]"
        echo ""
        echo "Show which hook files (and muster.json / .env) are approved on this"
        echo "machine: approved, changed, new, or missing."
        return 0
        ;;
      *) err "Unknown argument: $1"; return 1 ;;
    esac
  done

  if [[ "$json" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "read" || return 1
  fi
  if ! find_config &>/dev/null; then
    if [[ "$json" == "true" ]]; then
      _json_error "no_project" "No muster project found. Run 'muster setup' first."
    else
      err "No muster project found. Run 'muster setup' first."
    fi
    return 1
  fi
  # Only CONFIG_FILE is needed here: skip load_config's validation (a dozen
  # jq calls) so frontends can ask before every deploy without waiting.
  CONFIG_FILE=$(find_config)
  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"
  _hook_trust_resolve "$project_dir"
  local manifest="${_HOOK_TRUST_DIR}/hooks.manifest"

  local sig="none" fresh=false
  if [[ -f "$manifest" ]]; then
    _hook_manifest_verify_sig "$manifest"
    case $? in
      0) sig="valid" ;;
      1) sig="invalid"; fresh=true ;;
      *) sig="unsigned" ;;
    esac
  else
    fresh=true
  fi
  local security=true
  [[ "$(global_config_get "hook_security" 2>/dev/null || true)" == "off" ]] && security=false

  local files="" pending="" all_ok=true seen=" "
  local hooks_dir="${project_dir}/.muster/hooks"
  local svc_dir svc f key name
  local human=()
  local cfg
  cfg=$(_hook_config_file "$project_dir")

  # Every hook file, in the order they're reported
  local hook_files=() hook_svcs=()
  for svc_dir in "${hooks_dir}"/*/; do
    [[ -d "$svc_dir" ]] || continue
    svc="${svc_dir%/}"; svc="${svc##*/}"
    [[ "$svc" == "logs" || "$svc" == "pids" ]] && continue
    for f in "${svc_dir}"*.sh "${svc_dir}"justfile; do
      [[ -f "$f" ]] || continue
      hook_files[${#hook_files[@]}]="$f"
      hook_svcs[${#hook_svcs[@]}]="$svc"
    done
  done
  # Shared files: _shared/<rel>, plus helper dirs (not a service in muster.json)
  _hook_shared_files "$project_dir"
  local shared_files=() shared_keys=() si=0
  while (( si < ${#_HOOK_SHARED_KEYS[@]} )); do
    if [[ "${_HOOK_SHARED_KEYS[$si]}" == _shared/* ]]; then
      shared_keys[${#shared_keys[@]}]="${_HOOK_SHARED_KEYS[$si]}"
      shared_files[${#shared_files[@]}]="${_HOOK_SHARED_PATHS[$si]}"
    fi
    si=$(( si + 1 ))
  done
  _hooks_api_load "$manifest" ${hook_files[@]+"${hook_files[@]}"} ${shared_files[@]+"${shared_files[@]}"} \
    "$cfg" "${project_dir}/.env"
  [[ "${MUSTER_HOOK_UNSAFE:-}" == "1" ]] || \
    _hook_danger_prescan ${hook_files[@]+"${hook_files[@]}"} ${shared_files[@]+"${shared_files[@]}"}

  local hi=0
  while (( hi < ${#hook_files[@]} )); do
    f="${hook_files[$hi]}"; svc="${hook_svcs[$hi]}"
    hi=$(( hi + 1 ))
    name="${f##*/}"
    key="${svc}/${name}"
    seen="${seen}${key} "
    [[ -n "$files" ]] && files="${files},"
    _hooks_api_state "$manifest" "$fresh" "$key" "$f"
    local is_shared=false
    _hook_dir_is_helper "$svc" && is_shared=true
    _hooks_api_entry "$project_dir" "$key" "$f" "$svc" "$name" "$is_shared"
    files="${files}${_HOOKS_API_ENTRY}"
    human[${#human[@]}]="${_HOOKS_API_STATE}|${key}"
    if [[ "$_HOOKS_API_STATE" != "approved" ]]; then
      all_ok=false
      [[ -n "$pending" ]] && pending="${pending},"
      _json_str_v "$key"
      pending="${pending}${_JSON_Q}"
    fi
  done
  # _shared/ files: no service, they gate every service
  si=0
  while (( si < ${#shared_keys[@]} )); do
    key="${shared_keys[$si]}"; f="${shared_files[$si]}"
    si=$(( si + 1 ))
    seen="${seen}${key} "
    [[ -n "$files" ]] && files="${files},"
    _hooks_api_state "$manifest" "$fresh" "$key" "$f"
    _hooks_api_entry "$project_dir" "$key" "$f" "" "${key#_shared/}" true
    files="${files}${_HOOKS_API_ENTRY}"
    human[${#human[@]}]="${_HOOKS_API_STATE}|${key#_shared/} (shared)"
    if [[ "$_HOOKS_API_STATE" != "approved" ]]; then
      all_ok=false
      [[ -n "$pending" ]] && pending="${pending},"
      _json_str_v "$key"
      pending="${pending}${_JSON_Q}"
    fi
  done
  _hook_danger_prescan
  # Hooks approved earlier whose files are gone
  if [[ "$fresh" == "false" ]] && has_cmd jq; then
    while IFS= read -r key; do
      [[ -z "$key" || "$key" == _config/* ]] && continue
      [[ "$seen" == *" ${key} "* ]] && continue
      [[ -n "$files" ]] && files="${files},"
      if [[ "$key" == _shared/* ]]; then
        _hooks_api_state "$manifest" "$fresh" "$key" "${hooks_dir}/${key#_shared/}"
        _hooks_api_entry "$project_dir" "$key" "${hooks_dir}/${key#_shared/}" "" "${key#_shared/}" true
        human[${#human[@]}]="missing|${key#_shared/} (shared)"
      else
        _hooks_api_state "$manifest" "$fresh" "$key" "${hooks_dir}/${key}"
        local is_shared=false
        _hook_dir_is_helper "${key%%/*}" && is_shared=true
        _hooks_api_entry "$project_dir" "$key" "${hooks_dir}/${key}" "${key%%/*}" "${key#*/}" "$is_shared"
        human[${#human[@]}]="missing|${key}"
      fi
      files="${files}${_HOOKS_API_ENTRY}"
    done < <(_hooks_api_keys)
  fi

  # muster.json (or deploy.json) and .env
  local cfg_json="null" env_json="null"
  if [[ -n "$cfg" ]]; then
    name="${cfg##*/}"
    _hooks_api_state "$manifest" "$fresh" "_config/${name}" "$cfg"
    _hooks_api_entry "$project_dir" "_config/${name}" "$cfg" "" "$name"
    cfg_json="$_HOOKS_API_ENTRY"
    human[${#human[@]}]="${_HOOKS_API_STATE}|${name}"
    if [[ "$_HOOKS_API_STATE" != "approved" ]]; then
      all_ok=false
      [[ -n "$pending" ]] && pending="${pending},"
      _json_str_v "_config/${name}"
      pending="${pending}${_JSON_Q}"
    fi
  fi
  _hooks_api_manifest_get "_config/.env"
  local env_tracked="$_HOOKS_API_SHA"
  if [[ -f "${project_dir}/.env" || ( "$fresh" == "false" && -n "$env_tracked" ) ]]; then
    _hooks_api_state "$manifest" "$fresh" "_config/.env" "${project_dir}/.env"
    _hooks_api_entry "$project_dir" "_config/.env" "${project_dir}/.env" "" ".env"
    env_json="$_HOOKS_API_ENTRY"
    human[${#human[@]}]="${_HOOKS_API_STATE}|.env"
    if [[ "$_HOOKS_API_STATE" != "approved" ]]; then
      all_ok=false
      [[ -n "$pending" ]] && pending="${pending},"
      pending="${pending}\"_config/.env\""
    fi
  fi

  if [[ "$json" == "true" ]]; then
    printf '{"approved":%s,"security_enabled":%s,"trust_dir":%s,"manifest":%s,"signature":"%s","files":[%s],"config":%s,"env":%s,"pending":[%s]}\n' \
      "$all_ok" "$security" "$(_json_str "$_HOOK_TRUST_DIR")" "$(_json_str_or_null "$( [[ -f "$manifest" ]] && printf '%s' "$manifest")")" \
      "$sig" "$files" "$cfg_json" "$env_json" "$pending"
    return 0
  fi

  echo ""
  printf '%b\n' "  ${BOLD}Hook approval on this machine${RESET}"
  echo ""
  local e st k
  for e in ${human[@]+"${human[@]}"}; do
    st="${e%%|*}"; k="${e#*|}"
    case "$st" in
      approved) printf '  %b✓%b %s\n' "$GREEN" "$RESET" "$k" ;;
      changed) printf '  %b✗%b %s %b— changed since approval%b\n' "$RED" "$RESET" "$k" "$DIM" "$RESET" ;;
      missing) printf '  %b!%b %s %b— approved but missing%b\n' "$YELLOW" "$RESET" "$k" "$DIM" "$RESET" ;;
      *) printf '  %b!%b %s %b— not approved yet%b\n' "$YELLOW" "$RESET" "$k" "$DIM" "$RESET" ;;
    esac
  done
  echo ""
  if [[ "$all_ok" == "true" ]]; then
    ok "Everything is approved"
  else
    printf '  Review them, then run: muster hooks approve\n'
  fi
  echo ""
}

# muster hooks approve --yes [service…] [--json]
# Non-interactive approval: no prompt and no sudo; --yes is the explicit
# confirmation. Refuses hooks with dangerous commands (MUSTER_HOOK_UNSAFE=1
# bypasses, as everywhere else).
_hooks_cmd_approve_api() {
  local json=false yes=false
  local services=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --json) json=true; shift ;;
      --yes|-y) yes=true; shift ;;
      -*) err "Unknown flag: $1"; return 1 ;;
      *) services[${#services[@]}]="$1"; shift ;;
    esac
  done

  _hooks_api_fail() {
    if [[ "$json" == "true" ]]; then
      _json_error "$1" "$2"
    else
      err "$2"
    fi
  }

  if [[ "$json" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "deploy" || return 1
  fi
  if [[ "$yes" != "true" ]]; then
    _hooks_api_fail "confirmation_required" "Pass --yes to approve without a prompt: muster hooks approve --yes [service...]"
    return 1
  fi
  if ! find_config &>/dev/null; then
    _hooks_api_fail "no_project" "No muster project found. Run 'muster setup' first."
    return 1
  fi
  load_config
  local project_dir
  project_dir="$(dirname "$CONFIG_FILE")"
  local hooks_dir="${project_dir}/.muster/hooks"

  local s
  for s in ${services[@]+"${services[@]}"}; do
    if [[ -z "$s" || "$s" == */* || "$s" == *..* || ! -d "${hooks_dir}/${s}" ]]; then
      _hooks_api_fail "unknown_service" "No hooks for service: ${s}"
      return 1
    fi
  done
  local scope=()
  if (( ${#services[@]} > 0 )); then
    scope=("${services[@]}")
  else
    local d
    for d in "${hooks_dir}"/*/; do
      [[ -d "$d" ]] || continue
      s=$(basename "$d")
      [[ "$s" == "logs" || "$s" == "pids" ]] && continue
      scope[${#scope[@]}]="$s"
    done
  fi

  # Refuse dangerous hooks
  local dangers="" svc f d_lines
  for svc in ${scope[@]+"${scope[@]}"}; do
    for f in "${hooks_dir}/${svc}"/*.sh; do
      [[ -f "$f" ]] || continue
      d_lines=$(_hooks_api_dangers "$f")
      [[ -z "$d_lines" ]] && continue
      while IFS= read -r s; do
        [[ -n "$dangers" ]] && dangers="${dangers},"
        dangers="${dangers}{\"key\":$(_json_str "${svc}/$(basename "$f")"),\"issue\":$(_json_str "$s")}"
      done <<< "$d_lines"
    done
  done
  # Shared shell files (approved along with any service)
  _hook_shared_files "$project_dir"
  local si=0 sk
  while (( si < ${#_HOOK_SHARED_KEYS[@]} )); do
    sk="${_HOOK_SHARED_KEYS[$si]}"; f="${_HOOK_SHARED_PATHS[$si]}"
    si=$(( si + 1 ))
    [[ "$f" == *.sh || "$f" == *.bash ]] || continue
    # helper-dir hooks were scanned above when they're in scope
    [[ "$sk" != _shared/* ]] && _in_list "${sk%%/*}" "$(printf '%s\n' ${scope[@]+"${scope[@]}"})" && continue
    d_lines=$(_hooks_api_dangers "$f")
    [[ -z "$d_lines" ]] && continue
    while IFS= read -r s; do
      [[ -n "$dangers" ]] && dangers="${dangers},"
      dangers="${dangers}{\"key\":$(_json_str "$sk"),\"issue\":$(_json_str "$s")}"
    done <<< "$d_lines"
  done
  if [[ -n "$dangers" ]]; then
    if [[ "$json" == "true" ]]; then
      printf '{"error":"dangerous_hooks","message":"Cannot approve: dangerous commands found (fix them, or set MUSTER_HOOK_UNSAFE=1)","files":[%s]}\n' "$dangers" >&2
    else
      err "Cannot approve — dangerous commands found"
      printf '  %bFix the hooks first, or set MUSTER_HOOK_UNSAFE=1 to bypass%b\n' "${DIM}" "${RESET}"
    fi
    return 1
  fi

  # What's pending now (for the report), then approve exactly that
  _hook_trust_pending "$project_dir" ${scope[@]+"${scope[@]}"}
  local approved="" i=0 e k
  local env_changed=false
  if (( ${#services[@]} == 0 )); then
    _env_integrity_check "$project_dir"
    local erc=$?
    if [[ -f "${project_dir}/.env" ]] && { (( erc != 0 )) || [[ "$_HOOK_PENDING_FRESH" == "true" ]]; }; then
      env_changed=true
    fi
  fi
  while (( i < ${#_HOOK_PENDING[@]} )); do
    e="${_HOOK_PENDING[$i]}"; k="${e#*|}"; k="${k%%|*}"
    [[ -n "$approved" ]] && approved="${approved},"
    approved="${approved}{\"key\":$(_json_str "$k"),\"was\":$(_json_str "${e%%|*}")}"
    i=$(( i + 1 ))
  done
  if [[ "$env_changed" == "true" ]]; then
    [[ -n "$approved" ]] && approved="${approved},"
    approved="${approved}{\"key\":\"_config/.env\",\"was\":\"changed\"}"
  fi
  local count=$i
  [[ "$env_changed" == "true" ]] && count=$(( count + 1 ))

  if (( ${#services[@]} == 0 )); then
    _hook_manifest_approve "$project_dir" ""
  else
    _hook_trust_approve_pending "$project_dir" "${scope[@]}"
  fi

  if [[ "$json" == "true" ]]; then
    local svc_json="" sv
    for sv in ${scope[@]+"${scope[@]}"}; do
      [[ -n "$svc_json" ]] && svc_json="${svc_json},"
      svc_json="${svc_json}$(_json_str "$sv")"
    done
    printf '{"ok":true,"count":%d,"approved":[%s],"services":[%s],"trust_dir":%s}\n' \
      "$count" "$approved" "$svc_json" "$(_json_str "$_HOOK_TRUST_DIR")"
  else
    if (( count == 0 )); then
      ok "Nothing to approve — everything was already approved"
    else
      i=0
      while (( i < ${#_HOOK_PENDING[@]} )); do
        e="${_HOOK_PENDING[$i]}"; k="${e#*|}"; k="${k%%|*}"
        printf '    %s %b(%s)%b\n' "${k#_config/}" "$DIM" "${e%%|*}" "$RESET"
        i=$(( i + 1 ))
      done
      [[ "$env_changed" == "true" ]] && printf '    .env\n'
      ok "Approved ${count} file(s) on this machine"
    fi
  fi
  return 0
}
