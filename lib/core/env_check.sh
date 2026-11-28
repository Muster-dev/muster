#!/usr/bin/env bash
# muster/lib/core/env_check.sh — `muster env check` summary for the
# dashboard's Next step and for muster doctor.
#
# _env_check_present DIR          → 0 when DIR has a muster env store
# _env_check_json DIR [ENV] [--no-decrypt]
#                                 → prints the `env check --json` document
#                                   (--no-decrypt results are cached until
#                                   a store file changes: the dashboard
#                                   calls this on every refresh)
# _env_check_fix CODE KEY ENV     → prints the command that fixes one error
#                                   ("" when there is no single command:
#                                   integrity, secrets_invalid, undeclared)
#
# The check runs as `muster env check` in a subprocess, so nothing here
# touches secret values; the JSON never contains them.

_env_check_present() {
  local dir="$1"
  [[ -f "${dir}/muster.env.schema.json" || -d "${dir}/.muster/env" ]]
}

# Default env name, same rule as _env_default_name (MUSTER_ENV, muster.json
# env.default_env, "local") without sourcing the env store.
_env_check_default_env() {
  local dir="$1" name=""
  [[ -n "${MUSTER_ENV:-}" ]] && { printf '%s' "$MUSTER_ENV"; return 0; }
  if [[ -f "${dir}/muster.json" ]] && command -v jq >/dev/null 2>&1; then
    name=$(jq -r '.env.default_env // empty' "${dir}/muster.json" 2>/dev/null)
  fi
  printf '%s' "${name:-local}"
}

_env_check_json() {
  local dir="$1" env="${2:-}" nodec="${3:-}" cache f stale=false
  _env_check_present "$dir" || return 1
  [[ -z "$env" ]] && env=$(_env_check_default_env "$dir")
  [[ "$env" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$ ]] || return 1
  cache="${dir}/.muster/logs/.env_check.${env}.json"
  if [[ "$nodec" != "--no-decrypt" || ! -s "$cache" ]]; then
    stale=true
  else
    for f in "${dir}/muster.env.schema.json" "${dir}/muster.json" "${dir}/.muster/env" "${dir}/.muster/env"/*; do
      [[ -e "$f" ]] || continue
      if [[ "$f" -nt "$cache" ]]; then
        stale=true
        break
      fi
    done
  fi
  if [[ "$stale" == "true" ]]; then
    local out
    out=$(cd "$dir" && MUSTER_NO_VERIFY=true NO_COLOR=1 MUSTER_ENV_ROOT="$dir" \
      "$MUSTER_ROOT/bin/muster" env check --env "$env" --json ${nodec:+"$nodec"} </dev/null 2>/dev/null)
    printf '%s' "$out" | jq -e 'type == "object" and has("errors")' >/dev/null 2>&1 || return 1
    if [[ "$nodec" == "--no-decrypt" ]]; then
      mkdir -p "${dir}/.muster/logs" 2>/dev/null
      printf '%s\n' "$out" > "$cache" 2>/dev/null || true
    fi
    printf '%s\n' "$out"
    return 0
  fi
  cat "$cache"
}

_env_check_fix() {
  local code="$1" key="$2" env="$3" e=""
  [[ "$env" != "local" ]] && e=" --env ${env}"
  case "$code" in
    missing | invalid) [[ -n "$key" ]] && printf 'muster env set %s%s' "$key" "$e" ;;
    plaintext_secret) [[ -n "$key" ]] && printf 'muster env set %s --secret%s' "$key" "$e" ;;
    stale_flag) [[ -n "$key" ]] && printf 'muster flag unset %s%s' "$key" "$e" ;;
    not_initialized) printf 'muster env init' ;;
  esac
  return 0
}
