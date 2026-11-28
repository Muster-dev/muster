#!/usr/bin/env bash
# muster/lib/core/ai_provider.sh — Bring-your-own AI provider for `muster ask`
#
# Provider settings (global, ~/.muster/settings.json): ai.provider, ai.model,
# ai.base_url, ai.max_turns, ai.max_tokens, ai.effort. API keys never go in
# settings.json: they come from the environment (MUSTER_AI_API_KEY,
# OPENAI_API_KEY, ANTHROPIC_API_KEY) or the system keychain (macOS Keychain,
# secret-tool), with a 0600 file as the fallback on headless machines.
# Keys are passed on stdin or through files, never in argv.
# AI_* globals are read by lib/commands/ask_byo.sh
# shellcheck disable=SC2034

AI_PROVIDERS="anthropic openai openai-compatible ollama"
AI_KEYS_FILE="$HOME/.muster/tokens/ai.json"

# Resolved by _ai_resolve
AI_PROVIDER=""
AI_MODEL=""
AI_BASE_URL=""
AI_DIALECT=""     # anthropic | openai | ollama (wire format)
AI_KEY_SOURCE=""  # env name, "keychain", "file" or ""
_AI_ERR=""        # why _ai_resolve failed
_AI_ERR_CODE=""
_AI_KEY=""        # never exported, never printed

_ai_provider_valid() {
  case " $AI_PROVIDERS " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# Setting from ~/.muster/settings.json ("" when unset)
_ai_setting() {
  local v
  v=$(global_config_get "ai.$1" 2>/dev/null) || v=""
  [[ "$v" == "null" ]] && v=""
  printf '%s' "$v"
}

# Provider configured for plain `muster ask` (env, then settings; "" = hosted)
_ai_default_provider() {
  local p="${MUSTER_AI_PROVIDER:-}"
  [[ -z "$p" ]] && p=$(_ai_setting provider)
  printf '%s' "$p"
}

_ai_default_model() {
  case "$1" in
    anthropic) printf 'claude-opus-5-5' ;;
    openai) printf 'gpt-5' ;;
    ollama) printf 'llama3.1' ;;
    *) printf '' ;;
  esac
}

_ai_default_base_url() {
  case "$1" in
    anthropic) printf 'https://api.anthropic.com' ;;
    openai) printf 'https://api.openai.com/v1' ;;
    ollama) printf 'http://localhost:11434' ;;
    *) printf '' ;;
  esac
}

_ai_key_env_name() {
  case "$1" in
    anthropic) printf 'ANTHROPIC_API_KEY' ;;
    openai) printf 'OPENAI_API_KEY' ;;
    *) printf '' ;;
  esac
}

# An http(s) URL without whitespace, quotes or shell/JSON specials
_ai_url_valid() {
  [[ "$1" =~ ^https?://[A-Za-z0-9] ]] || return 1
  case "$1" in
    *[[:space:]\"\'\`\$\\\<\>\{\}\|\^]*) return 1 ;;
  esac
  return 0
}

# Host part of a URL (for "data goes to <host>")
_ai_url_host() {
  local u="${1#*://}"
  u="${u%%/*}"
  printf '%s' "${u##*@}"
}

# True for localhost / loopback endpoints (nothing leaves the machine)
_ai_url_is_local() {
  local h
  h=$(_ai_url_host "$1")
  h="${h%:*}"
  case "$h" in
    localhost | 127.* | "[::1]" | ::1 | 0.0.0.0) return 0 ;;
  esac
  return 1
}

# A plausible API key: no whitespace, quotes or backslashes (it is written
# into a header file and, on macOS, into `security -i` on stdin)
_ai_key_valid() {
  local re='^[A-Za-z0-9._~+/=:-]+$'
  [[ ${#1} -ge 8 && ${#1} -le 512 && "$1" =~ $re ]]
}

_ai_model_valid() {
  local re='^[A-Za-z0-9._:/@+-]+$'
  [[ ${#1} -le 200 && "$1" =~ $re ]]
}

_ai_keychain_ok() {
  [[ -z "${MUSTER_CLOUD_NO_KEYCHAIN:-}${MUSTER_AI_NO_KEYCHAIN:-}" ]] || return 1
  command -v security >/dev/null 2>&1 || command -v secret-tool >/dev/null 2>&1
}

_ai_keys_file_init() {
  mkdir -p "$HOME/.muster/tokens" 2>/dev/null
  chmod 700 "$HOME/.muster" "$HOME/.muster/tokens" 2>/dev/null || true
  [[ -f "$AI_KEYS_FILE" ]] || (umask 077 && printf '{"keys":{}}\n' > "$AI_KEYS_FILE")
  chmod 600 "$AI_KEYS_FILE" 2>/dev/null || true
}

# Stored key for a provider on stdout (keychain first, then the 0600 file)
_ai_key_get_stored() {
  local p="$1" v=""
  if _ai_keychain_ok; then
    if command -v security >/dev/null 2>&1; then
      v=$(security find-generic-password -a "muster-ai" -s "muster-key_${p}" -w 2>/dev/null) || v=""
    else
      v=$(secret-tool lookup service "muster-ai" key "key_${p}" 2>/dev/null) || v=""
    fi
    if [[ -n "$v" ]]; then
      AI_KEY_SOURCE="keychain"
      printf '%s' "$v"
      return 0
    fi
  fi
  [[ -f "$AI_KEYS_FILE" ]] || return 1
  v=$(jq -r --arg p "$p" '.keys[$p] // empty' "$AI_KEYS_FILE" 2>/dev/null) || v=""
  [[ -n "$v" ]] || return 1
  AI_KEY_SOURCE="file"
  printf '%s' "$v"
}

# Where a stored key lives: "file" or "keychain"
_ai_key_stored_where() {
  if [[ -f "$AI_KEYS_FILE" ]] && jq -e --arg p "$1" '.keys[$p] // empty' "$AI_KEYS_FILE" >/dev/null 2>&1; then
    printf 'file'
  else
    printf 'keychain'
  fi
}

# Store the key read from stdin. Never takes it as an argument.
_ai_key_store() {
  local p="$1" k=""
  IFS= read -r k || [[ -n "$k" ]] || return 1
  _ai_key_valid "$k" || return 2
  if _ai_keychain_ok; then
    if command -v security >/dev/null 2>&1; then
      # `security -i` reads the command from stdin: the key stays out of argv
      if printf 'add-generic-password -U -a "muster-ai" -s "muster-key_%s" -w "%s"\n' "$p" "$k" |
        security -i >/dev/null 2>&1 &&
        [[ -n "$(security find-generic-password -a "muster-ai" -s "muster-key_${p}" -w 2>/dev/null)" ]]; then
        _ai_key_delete_file "$p"
        return 0
      fi
    elif printf '%s' "$k" | secret-tool store --label="muster ${p} API key" service "muster-ai" key "key_${p}" 2>/dev/null; then
      _ai_key_delete_file "$p"
      return 0
    fi
  fi
  _ai_keys_file_init
  local tmp="${AI_KEYS_FILE}.tmp.$$"
  (umask 077 && jq --arg p "$p" --rawfile v <(printf '%s' "$k") '.keys[$p] = $v' "$AI_KEYS_FILE" > "$tmp") &&
    mv "$tmp" "$AI_KEYS_FILE" || {
    rm -f "$tmp"
    return 1
  }
  chmod 600 "$AI_KEYS_FILE" 2>/dev/null || true
}

_ai_key_delete_file() {
  [[ -f "$AI_KEYS_FILE" ]] || return 0
  local tmp="${AI_KEYS_FILE}.tmp.$$"
  (umask 077 && jq --arg p "$1" 'del(.keys[$p])' "$AI_KEYS_FILE" > "$tmp") && mv "$tmp" "$AI_KEYS_FILE"
  rm -f "$tmp"
}

_ai_key_delete() {
  local p="$1"
  if _ai_keychain_ok; then
    if command -v security >/dev/null 2>&1; then
      security delete-generic-password -a "muster-ai" -s "muster-key_${p}" >/dev/null 2>&1 || true
    else
      secret-tool clear service "muster-ai" key "key_${p}" >/dev/null 2>&1 || true
    fi
  fi
  _ai_key_delete_file "$p"
}

# Resolve provider, model, base URL and key into AI_* / _AI_KEY.
# Usage: _ai_resolve provider [model] [base_url]
# Prints an error message and returns 1 when something is missing.
_ai_resolve() {
  local p="$1" m="${2:-}" b="${3:-}" configured
  _AI_ERR=""
  _AI_ERR_CODE="provider_config"
  if ! _ai_provider_valid "$p"; then
    _AI_ERR_CODE=unknown_provider; printf -v _AI_ERR 'Unknown provider: %s (anthropic, openai, openai-compatible, ollama)' "$p"
    return 1
  fi
  configured=$(_ai_setting provider)
  [[ -z "$m" ]] && m="${MUSTER_AI_MODEL:-}"
  [[ -z "$b" ]] && b="${MUSTER_AI_BASE_URL:-}"
  # ai.model / ai.base_url belong to the configured provider only
  if [[ "$configured" == "$p" ]]; then
    [[ -z "$m" ]] && m=$(_ai_setting model)
    [[ -z "$b" ]] && b=$(_ai_setting base_url)
  fi
  [[ -z "$m" ]] && m=$(_ai_default_model "$p")
  [[ -z "$b" ]] && b=$(_ai_default_base_url "$p")
  if [[ -z "$b" ]]; then
    printf -v _AI_ERR '%s needs --base-url (for example https://openrouter.ai/api/v1 or http://localhost:1234/v1)' "$p"
    return 1
  fi
  if [[ -z "$m" ]]; then
    printf -v _AI_ERR '%s needs --model (or: muster settings --global ai.model <name>)' "$p"
    return 1
  fi
  if ! _ai_url_valid "$b"; then
    printf -v _AI_ERR 'Invalid base URL: %s' "$b"
    return 1
  fi
  if ! _ai_model_valid "$m"; then
    printf -v _AI_ERR 'Invalid model name: %s' "$m"
    return 1
  fi
  b="${b%/}"
  case "$p" in
    anthropic)
      AI_DIALECT="anthropic"
      b="${b%/v1}"
      ;;
    ollama)
      AI_DIALECT="ollama"
      b="${b%/v1}"
      b="${b%/api}"
      ;;
    *) AI_DIALECT="openai" ;;
  esac

  # Key: MUSTER_AI_API_KEY, the provider's own variable, then the keychain
  local envname
  envname=$(_ai_key_env_name "$p")
  _AI_KEY=""
  AI_KEY_SOURCE=""
  if [[ -n "${MUSTER_AI_API_KEY:-}" ]]; then
    _AI_KEY="$MUSTER_AI_API_KEY"
    AI_KEY_SOURCE="MUSTER_AI_API_KEY"
  elif [[ -n "$envname" && -n "${!envname:-}" ]]; then
    _AI_KEY="${!envname}"
    AI_KEY_SOURCE="$envname"
  else
    _AI_KEY=$(_ai_key_get_stored "$p") || _AI_KEY=""
    [[ -n "$_AI_KEY" ]] && AI_KEY_SOURCE=$(_ai_key_stored_where "$p")
  fi
  if [[ -z "$_AI_KEY" ]]; then
    case "$p" in
      anthropic | openai)
        _AI_ERR_CODE=missing_api_key; printf -v _AI_ERR 'No API key for %s. Set %s (or MUSTER_AI_API_KEY), or store one with: muster settings --global ai.api_key set' "$p" "$envname"
        return 1
        ;;
    esac
  elif ! _ai_key_valid "$_AI_KEY"; then
    _AI_KEY=""
    printf -v _AI_ERR 'The %s API key from %s has an unexpected format (spaces or quotes?)' "$p" "${AI_KEY_SOURCE:-the keychain}"
    return 1
  fi
  # Never send a key in clear text to another machine
  if [[ -n "$_AI_KEY" && "$b" == http://* ]] && ! _ai_url_is_local "$b"; then
    _AI_KEY=""
    _AI_ERR_CODE=insecure_base_url; printf -v _AI_ERR 'Refusing to send an API key over plain http to %s. Use an https:// base URL.' "$(_ai_url_host "$b")"
    return 1
  fi

  AI_PROVIDER="$p"
  AI_MODEL="$m"
  AI_BASE_URL="$b"
  return 0
}

# Numeric limit from env / settings with bounds. Usage: _ai_limit env key default min max
_ai_limit() {
  local envname="$1" key="$2" def="$3" min="$4" max="$5" v
  v="${!envname:-}"
  [[ -z "$v" ]] && v=$(_ai_setting "$key")
  [[ "$v" =~ ^[0-9]+$ ]] || v="$def"
  ((v < min)) && v="$min"
  ((v > max)) && v="$max"
  printf '%s' "$v"
}

# ── muster settings --global ai.* ──
# Usage: _ai_settings_cli key [value]
_ai_settings_cli() {
  local key="$1" value="${2:-}"
  case "$key" in
    ai.provider)
      if [[ -z "$value" ]]; then
        printf '%s\n' "$(_ai_setting provider)"
        return 0
      fi
      if [[ "$value" == "off" || "$value" == "muster" || "$value" == "hosted" ]]; then
        global_config_set "ai.provider" 'null'
        ok "ai.provider cleared (muster ask uses the hosted Muster Assistant)"
        return 0
      fi
      _ai_provider_valid "$value" || {
        err "ai.provider must be one of: ${AI_PROVIDERS} (or off)"
        return 1
      }
      global_config_set "ai.provider" "\"$value\""
      ;;
    ai.model)
      [[ -z "$value" ]] && { printf '%s\n' "$(_ai_setting model)"; return 0; }
      if [[ "$value" == "off" ]]; then global_config_set "ai.model" 'null'; ok "ai.model cleared"; return 0; fi
      _ai_model_valid "$value" || { err "Invalid model name"; return 1; }
      global_config_set "ai.model" "\"$value\""
      ;;
    ai.base_url)
      [[ -z "$value" ]] && { printf '%s\n' "$(_ai_setting base_url)"; return 0; }
      if [[ "$value" == "off" ]]; then global_config_set "ai.base_url" 'null'; ok "ai.base_url cleared"; return 0; fi
      _ai_url_valid "$value" || { err "ai.base_url must be an http(s) URL"; return 1; }
      global_config_set "ai.base_url" "\"${value%/}\""
      ;;
    ai.max_turns | ai.max_tokens)
      [[ -z "$value" ]] && { printf '%s\n' "$(_ai_setting "${key#ai.}")"; return 0; }
      [[ "$value" =~ ^[0-9]+$ ]] || { err "${key} must be a number"; return 1; }
      global_config_set "$key" "$value"
      ;;
    ai.effort)
      [[ -z "$value" ]] && { printf '%s\n' "$(_ai_setting effort)"; return 0; }
      case "$value" in
        off) global_config_set "ai.effort" 'null'; ok "ai.effort cleared"; return 0 ;;
        low | medium | high | xhigh | max) global_config_set "ai.effort" "\"$value\"" ;;
        *) err "ai.effort must be low, medium, high, xhigh, max or off (Anthropic only)"; return 1 ;;
      esac
      ;;
    ai.api_key)
      local p
      p=$(_ai_default_provider)
      if [[ -z "$p" ]] || ! _ai_provider_valid "$p"; then
        err "Set the provider first: muster settings --global ai.provider <anthropic|openai|openai-compatible|ollama>"
        return 1
      fi
      case "$value" in
        "")
          if _ai_key_get_stored "$p" >/dev/null; then
            printf 'set for %s (%s)\n' "$p" "$(_ai_key_stored_where "$p")"
          else
            printf 'not set for %s\n' "$p"
          fi
          return 0
          ;;
        set)
          local rc=0
          if [[ -t 0 ]]; then
            printf '  %s API key (hidden): ' "$p" >&2
            local k=""
            IFS= read -rs k || true
            printf '\n' >&2
            _ai_key_store "$p" < <(printf '%s\n' "$k") || rc=$?
            k=""
          else
            # Non-interactive: read the key from stdin (printf %s "$KEY" | …)
            _ai_key_store "$p" || rc=$?
          fi
          case "$rc" in
            0) ok "API key stored for ${p}$(_ai_keychain_ok && printf ' (keychain)' || printf ' (~/.muster/tokens/ai.json, 0600)')" ;;
            2) err "That doesn't look like an API key (no spaces or quotes, 8-512 characters)"; return 1 ;;
            *) err "Couldn't store the API key"; return 1 ;;
          esac
          return 0
          ;;
        off | delete | remove)
          _ai_key_delete "$p"
          ok "API key removed for ${p}"
          return 0
          ;;
        *)
          err "Don't pass the key on the command line. Run: muster settings --global ai.api_key set"
          echo "  (it prompts without echo, or reads the key from stdin when piped)"
          return 1
          ;;
      esac
      ;;
    *)
      err "Unknown AI setting: ${key}"
      echo "  Valid keys: ai.provider, ai.model, ai.base_url, ai.api_key, ai.max_turns, ai.max_tokens, ai.effort"
      return 1
      ;;
  esac
  ok "${key} = ${value}"
}
