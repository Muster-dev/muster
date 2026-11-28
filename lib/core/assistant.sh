#!/usr/bin/env bash
# muster/lib/core/assistant.sh — Muster Assistant availability + consent
#
# Small and dependency-light so `muster deploy` can ask "should I offer
# Explain with AI?" without loading the whole assistant client.

MUSTER_ASSIST_DEFAULT_URL="https://cloud.getmuster.dev"

# Base URL of the assistant server (no trailing slash)
_assistant_url() {
  local url="${MUSTER_ASSIST_URL:-}"
  if [[ -z "$url" ]]; then
    url=$(global_config_get "cloud.assist_url" 2>/dev/null)
    [[ "$url" == "null" ]] && url=""
  fi
  [[ -z "$url" ]] && url="$MUSTER_ASSIST_DEFAULT_URL"
  printf '%s' "${url%/}"
}

# True when the global kill switch is on (muster settings --global assistant off)
_assistant_disabled() {
  local v
  v=$(global_config_get "assistant" 2>/dev/null)
  [[ "$v" == "off" ]]
}

# The Fleet Cloud CLI token (empty when not logged in)
_assistant_token() {
  if ! declare -f _fleet_cloud_token_get >/dev/null 2>&1; then
    source "$MUSTER_ROOT/lib/core/cloud.sh"
  fi
  _fleet_cloud_token_get default 2>/dev/null
}

# True when `muster ask` can run: not disabled, curl + jq present, logged in
_assistant_available() {
  _assistant_disabled && return 1
  command -v curl >/dev/null 2>&1 || return 1
  command -v jq >/dev/null 2>&1 || return 1
  # Your own AI provider (muster settings --global ai.provider …) needs no login
  local p="${MUSTER_AI_PROVIDER:-}"
  [[ -z "$p" ]] && p=$(global_config_get "ai.provider" 2>/dev/null)
  [[ -n "$p" && "$p" != "null" && "$p" != "muster" && "$p" != "hosted" ]] && return 0
  [[ -n "$(_assistant_token)" ]]
}

# ── Per-project consent (.muster/assistant.json, gitignored) ──
#   {"consent": true, …}                       the hosted Muster Assistant
#   {"providers": {"openai": {"consent": true, …}}}  muster ask --provider (BYO)

_assistant_consent_file() {
  printf '%s/.muster/assistant.json' "$1"
}

# Usage: _assistant_has_consent project_dir [provider]
_assistant_has_consent() {
  local f
  f=$(_assistant_consent_file "$1")
  [[ -f "$f" ]] || return 1
  if [[ -n "${2:-}" ]]; then
    [[ "$(jq -r --arg p "$2" '.providers[$p].consent // false' "$f" 2>/dev/null)" == "true" ]]
  else
    [[ "$(jq -r '.consent // false' "$f" 2>/dev/null)" == "true" ]]
  fi
}

# Usage: _assistant_save_consent project_dir [provider]
_assistant_save_consent() {
  local project_dir="$1" provider="${2:-}" f who ts cur
  f=$(_assistant_consent_file "$project_dir")
  mkdir -p "$(dirname "$f")"
  who=$(whoami 2>/dev/null || echo "")
  ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  cur='{}'
  if [[ -f "$f" ]] && jq -e 'type == "object"' "$f" >/dev/null 2>&1; then
    cur=$(cat "$f")
  fi
  (umask 077 && printf '%s' "$cur" | jq --arg who "$who" --arg ts "$ts" --arg p "$provider" '
    if $p == "" then . + {consent: true, granted_at: $ts, granted_by: $who}
    else .providers = ((.providers // {}) | if type == "object" then . else {} end)
      | .providers[$p] = {consent: true, granted_at: $ts, granted_by: $who} end' > "${f}.tmp.$$") &&
    mv "${f}.tmp.$$" "$f" || {
    rm -f "${f}.tmp.$$"
    return 1
  }
  chmod 600 "$f" 2>/dev/null || true

  # Keep it out of git (it is per-person, per-machine)
  local gi="${project_dir}/.gitignore"
  if [[ -f "$gi" ]]; then
    grep -qF '.muster/assistant.json' "$gi" 2>/dev/null || printf '%s\n' '.muster/assistant.json' >> "$gi"
  elif [[ -d "${project_dir}/.git" ]]; then
    printf '%s\n' '.muster/assistant.json' > "$gi"
  fi
}

# ── Per-server consent (remote mode: muster ask --server <name>) ──
# ~/.muster/assistant/servers.json (0600):
#   {"servers": {"<name>": {"consent": true, "granted_at", "granted_by"}}}

_assistant_servers_file() {
  printf '%s/.muster/assistant/servers.json' "$HOME"
}

# Usage: _assistant_server_has_consent name [provider]
_assistant_server_has_consent() {
  local f
  f=$(_assistant_servers_file)
  [[ -f "$f" ]] || return 1
  if [[ -n "${2:-}" ]]; then
    [[ "$(jq -r --arg n "$1" --arg p "$2" '.servers[$n].providers[$p].consent // false' "$f" 2>/dev/null)" == "true" ]]
  else
    [[ "$(jq -r --arg n "$1" '.servers[$n].consent // false' "$f" 2>/dev/null)" == "true" ]]
  fi
}

# Usage: _assistant_save_server_consent name [provider]
_assistant_save_server_consent() {
  local name="$1" provider="${2:-}" f dir who ts cur tmp
  f=$(_assistant_servers_file)
  dir=$(dirname "$f")
  mkdir -p "$dir" || return 1
  chmod 700 "$dir" 2>/dev/null || true
  cur='{"servers":{}}'
  if [[ -f "$f" ]] && jq -e 'type == "object"' "$f" >/dev/null 2>&1; then
    cur=$(cat "$f")
  fi
  who=$(whoami 2>/dev/null || echo "")
  ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  tmp="${f}.tmp.$$"
  (umask 077 && printf '%s' "$cur" | jq --arg n "$name" --arg who "$who" --arg ts "$ts" --arg p "$provider" \
    '.servers = ((.servers // {}) | if type == "object" then . else {} end)
     | .servers[$n] = ((.servers[$n] // {}) | if type == "object" then . else {} end)
     | if $p == "" then .servers[$n] += {consent: true, granted_at: $ts, granted_by: $who}
       else .servers[$n].providers = ((.servers[$n].providers // {}) | if type == "object" then . else {} end)
         | .servers[$n].providers[$p] = {consent: true, granted_at: $ts, granted_by: $who} end' > "$tmp") || {
    rm -f "$tmp"
    return 1
  }
  mv "$tmp" "$f" || return 1
  chmod 600 "$f" 2>/dev/null || true
}
