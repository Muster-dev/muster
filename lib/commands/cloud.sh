#!/usr/bin/env bash
# muster/lib/commands/cloud.sh — Fleet Cloud account: login, logout, status
#
# Login uses the device authorization flow: the CLI asks the relay for a
# short code, you approve it in the browser at cloud.getmuster.dev/device,
# and the relay hands back a CLI token scoped to your org. The token is
# stored in the system keychain (file fallback, 0600) and never written to
# a project or printed.

source "$MUSTER_ROOT/lib/core/cloud.sh"
source "$MUSTER_ROOT/lib/core/credentials.sh"
declare -f _activity_enabled >/dev/null 2>&1 || source "$MUSTER_ROOT/lib/core/activity.sh"

MUSTER_CLOUD_DEFAULT_RELAY="${MUSTER_CLOUD_RELAY:-https://relay.getmuster.dev}"

# Relay base URL as https://… for REST calls (accepts wss://, ws://, http(s)://)
_cloud_http_base() {
  local url="${1%/}"
  url="${url%/v1/tunnel}"
  case "$url" in
    wss://*) url="https://${url#wss://}" ;;
    ws://*) url="http://${url#ws://}" ;;
    http://* | https://*) ;;
    *) url="https://${url}" ;;
  esac
  printf '%s' "$url"
}

# Relay URL as wss://… for the tunnel
_cloud_ws_url() {
  local base
  base=$(_cloud_http_base "$1")
  case "$base" in
    https://*) printf 'wss://%s' "${base#https://}" ;;
    http://*) printf 'ws://%s' "${base#http://}" ;;
  esac
}

# Read a top-level string field from a JSON document on stdin
_cloud_json_field() {
  local field="$1"
  if has_cmd jq; then
    jq -r --arg f "$field" '.[$f] // empty' 2>/dev/null
  elif has_cmd python3; then
    python3 -c 'import json,sys
try:
    v = json.load(sys.stdin).get(sys.argv[1], "")
    print("" if v is None else v)
except Exception:
    pass' "$field"
  fi
}

# POST JSON. Sets _CLOUD_HTTP_STATUS and _CLOUD_HTTP_BODY in the current
# shell (call it directly, not inside $(...), or the values are lost).
_CLOUD_HTTP_STATUS=""
_CLOUD_HTTP_BODY=""
_cloud_post() {
  local url="$1" body="$2" out
  if ! out=$(curl -sS --max-time 15 -w '\n%{http_code}' \
    -H 'Content-Type: application/json' \
    -H "User-Agent: muster/${MUSTER_VERSION:-dev}" \
    -H "$(_muster_client_header)" \
    -X POST --data "$body" "$url" 2>/dev/null); then
    _CLOUD_HTTP_STATUS="000"
    _CLOUD_HTTP_BODY=""
    return 1
  fi
  _CLOUD_HTTP_STATUS="${out##*$'\n'}"
  _CLOUD_HTTP_BODY="${out%$'\n'*}"
}

# "too old for Fleet Cloud" (after _cloud_client_rejected matched)
_cloud_print_rejected() {
  err "$_CLOUD_REJECT_MSG"
  if [[ "$_CLOUD_REJECT_CODE" == "client_outdated" && -n "$_CLOUD_REJECT_MIN" ]]; then
    printf '%b\n' "  ${DIM}Fleet Cloud needs muster ${_CLOUD_REJECT_MIN} or newer (this is ${MUSTER_VERSION:-dev}).${RESET}"
  fi
}

_cloud_json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

_cloud_open_browser() {
  local url="$1"
  [[ -n "${MUSTER_NO_BROWSER:-}" ]] && return 1
  if [[ "$MUSTER_OS" == "macos" ]] && has_cmd open; then
    open "$url" >/dev/null 2>&1 && return 0
  fi
  if has_cmd xdg-open && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    xdg-open "$url" >/dev/null 2>&1 && return 0
  fi
  return 1
}

cmd_cloud() {
  local sub="${1:-status}"
  shift 2>/dev/null || true
  case "$sub" in
    login) _cloud_login "$@" ;;
    logout) _cloud_logout "$@" ;;
    status | whoami) _cloud_status "$@" ;;
    connect) _cloud_connect "$@" ;;
    activity) _cloud_activity "$@" ;;
    notify) _cloud_notify "$@" ;;
    -h | --help | help) _cloud_help ;;
    *)
      _unknown_command cloud "$sub" login logout status connect
      return 1
      ;;
  esac
}

_cloud_help() {
  echo "Usage: muster cloud <command>"
  echo ""
  echo "Connect this machine to your Fleet Cloud account."
  echo ""
  echo "Commands:"
  echo "  login [--relay <url>] [--qr]"
  echo "                          Sign in through the browser (device code);"
  echo "                          --qr also prints a QR code (needs qrencode)"
  echo "  logout                  Forget the stored token on this machine"
  echo "  status [--json]         Show account, relay and connection status"
  echo "  connect                 Pair this server with Fleet Cloud (installs"
  echo "                          muster-agent, shows a code + QR to approve)"
  echo "                          Flags: --name <n> --project <dir> --relay <url>"
  echo "                                 --service | --no-service  --yes"
  echo "  activity [--json] [--limit N]"
  echo "                          Recent deploys, rollbacks and restarts reported"
  echo "                          to your account (default 20, max 200)"
  echo "  notify test [--json]    Send a test alert to your configured channels"
  echo "                          (Muster Pro)"
  echo ""
  echo "Deploy activity:"
  echo "  When signed in, each deploy, rollback, restart, promote and abort sends"
  echo "  one event (names, versions, results; never logs or secrets) to your"
  echo "  dashboard. Turn off: muster settings --global cloud.activity off,"
  echo "  \"cloud\": {\"activity\": false} in muster.json, or MUSTER_CLOUD_ACTIVITY=0."
  echo "  Details: docs/cloud-activity.md"
  echo ""
  echo "Environment:"
  echo "  MUSTER_CLOUD_RELAY      Relay URL (default: https://relay.getmuster.dev)"
  echo "  MUSTER_CLOUD_API        Dashboard API (default: https://cloud.getmuster.dev)"
  echo "  MUSTER_CLOUD_ACTIVITY=0 Don't report deploy activity"
  echo "  MUSTER_NO_BROWSER=1     Don't try to open a browser"
  echo "  MUSTER_CLOUD_NO_KEYCHAIN=1  Keep the token in ~/.muster/tokens (0600),"
  echo "                          not the system keychain"
}

_cloud_login() {
  local relay="" qr=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --qr)
        qr=true
        shift
        ;;
      --relay)
        relay="${2:-}"
        shift 2
        ;;
      --relay=*)
        relay="${1#--relay=}"
        shift
        ;;
      *)
        _unknown_flag "$1" cloud
        return 1
        ;;
    esac
  done
  [[ -z "$relay" ]] && relay=$(global_config_get "cloud.relay" 2>/dev/null)
  [[ -z "$relay" || "$relay" == "null" ]] && relay="$MUSTER_CLOUD_DEFAULT_RELAY"

  if ! has_cmd curl; then
    err "curl is required for muster cloud login"
    return 1
  fi
  if ! has_cmd jq && ! has_cmd python3; then
    err "jq (or python3) is required for muster cloud login"
    return 1
  fi

  local base host client_name body resp
  base=$(_cloud_http_base "$relay")
  host=$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo "this machine")
  # "(macOS)" lets the dashboard show which kind of computer signed in.
  local os_label
  case "$(uname -s 2>/dev/null)" in
    Darwin) os_label="macOS" ;;
    Linux) os_label="Linux" ;;
    *) os_label="" ;;
  esac
  client_name="muster-cli on ${host}${os_label:+ (${os_label})}"

  body="{\"client_name\":\"$(_cloud_json_escape "$client_name")\"}"
  _cloud_post "${base}/api/v1/device/code" "$body" || true
  resp="$_CLOUD_HTTP_BODY"
  if [[ "$_CLOUD_HTTP_STATUS" != "200" ]]; then
    if _cloud_client_rejected "$_CLOUD_HTTP_STATUS" "$resp"; then
      _cloud_print_rejected
      return 1
    elif [[ "$_CLOUD_HTTP_STATUS" == "000" ]]; then
      err "Can't reach the relay at ${base}"
      printf '%b\n' "  ${DIM}Check your connection, or pass --relay <url> for a self-hosted relay.${RESET}"
    else
      err "The relay refused the login request (HTTP ${_CLOUD_HTTP_STATUS})"
    fi
    return 1
  fi

  local device_code user_code verify_uri verify_complete interval expires_in
  device_code=$(printf '%s' "$resp" | _cloud_json_field device_code)
  user_code=$(printf '%s' "$resp" | _cloud_json_field user_code)
  verify_uri=$(printf '%s' "$resp" | _cloud_json_field verification_uri)
  verify_complete=$(printf '%s' "$resp" | _cloud_json_field verification_uri_complete)
  interval=$(printf '%s' "$resp" | _cloud_json_field interval)
  expires_in=$(printf '%s' "$resp" | _cloud_json_field expires_in)
  [[ -z "$verify_complete" ]] && verify_complete="${verify_uri}?code=${user_code}"
  [[ "$interval" =~ ^[0-9]+$ ]] || interval=5
  [[ "$expires_in" =~ ^[0-9]+$ ]] || expires_in=600

  if [[ -z "$device_code" || -z "$user_code" ]]; then
    err "Unexpected response from the relay"
    return 1
  fi

  echo ""
  printf '  %bYour code:%b  %b%s%b\n' "$DIM" "$RESET" "${BOLD}${ACCENT_BRIGHT}" "$user_code" "$RESET"
  echo ""
  if _cloud_open_browser "$verify_complete"; then
    printf '  Opened %b%s%b in your browser.\n' "$WHITE" "$verify_uri" "$RESET"
  else
    printf '  Open %b%s%b and enter the code.\n' "$WHITE" "$verify_complete" "$RESET"
  fi
  [[ "$qr" == "true" ]] && _cloud_print_qr "$verify_complete"
  printf '  %bWaiting for approval… (Ctrl+C to cancel)%b\n' "$DIM" "$RESET"

  local waited=0 err_code token org_id org_name name token_id relay_url
  while ((waited < expires_in)); do
    sleep "$interval"
    waited=$((waited + interval))
    _cloud_post "${base}/api/v1/device/token" "{\"device_code\":\"$(_cloud_json_escape "$device_code")\"}" || true
    resp="$_CLOUD_HTTP_BODY"
    if [[ "$_CLOUD_HTTP_STATUS" == "200" ]]; then
      token=$(printf '%s' "$resp" | _cloud_json_field token)
      org_id=$(printf '%s' "$resp" | _cloud_json_field org_id)
      org_name=$(printf '%s' "$resp" | _cloud_json_field org_name)
      name=$(printf '%s' "$resp" | _cloud_json_field name)
      token_id=$(printf '%s' "$resp" | _cloud_json_field token_id)
      relay_url=$(printf '%s' "$resp" | _cloud_json_field relay_url)
      break
    fi
    if _cloud_client_rejected "$_CLOUD_HTTP_STATUS" "$resp"; then
      echo ""
      _cloud_print_rejected
      return 1
    fi
    err_code=$(printf '%s' "$resp" | _cloud_json_field error)
    case "$err_code" in
      authorization_pending) ;;
      slow_down) interval=$((interval + 5)) ;;
      access_denied)
        echo ""
        err "Login was denied in the browser."
        return 1
        ;;
      expired_token)
        echo ""
        err "The code expired. Run muster cloud login again."
        return 1
        ;;
      *)
        [[ "$_CLOUD_HTTP_STATUS" == "000" ]] && continue
        echo ""
        err "Login failed (HTTP ${_CLOUD_HTTP_STATUS}${err_code:+, ${err_code}})"
        return 1
        ;;
    esac
  done

  if [[ -z "${token:-}" ]]; then
    echo ""
    err "Timed out waiting for approval. Run muster cloud login again."
    return 1
  fi
  case "$token" in
    mst_cli_*) ;;
    *)
      err "The relay returned an unexpected credential type; not saving it."
      return 1
      ;;
  esac

  [[ -z "$relay_url" ]] && relay_url=$(_cloud_ws_url "$base")
  _fleet_cloud_token_set "default" "$token" || {
    err "Couldn't store the token securely"
    return 1
  }
  global_config_set "cloud.relay" "\"$(_cloud_json_escape "$relay_url")\"" >/dev/null 2>&1
  global_config_set "cloud.org_id" "\"$(_cloud_json_escape "$org_id")\"" >/dev/null 2>&1
  global_config_set "cloud.token_ref" '"default"' >/dev/null 2>&1
  global_config_set "cloud.token_id" "\"$(_cloud_json_escape "$token_id")\"" >/dev/null 2>&1
  global_config_set "cloud.name" "\"$(_cloud_json_escape "$name")\"" >/dev/null 2>&1
  global_config_set "cloud.org_name" "\"$(_cloud_json_escape "$org_name")\"" >/dev/null 2>&1

  echo ""
  ok "Logged in to Fleet Cloud"
  printf '  %bAccount:%b  %s\n' "$DIM" "$RESET" "$(_cloud_org_label "$org_id" "$org_name")"
  echo ""
  printf '  %bNext%b\n' "$BOLD" "$RESET"
  printf '    %bmuster cloud connect%b   on a server, to add it to your fleet\n' "$ACCENT" "$RESET"
  printf '    %bmuster ask%b             ask the assistant why a deploy failed\n' "$ACCENT" "$RESET"
  printf '    %b%s%b\n' "$DIM" "${verify_uri%/device}" "$RESET"
}

# Clerk personal accounts have org IDs like org_user_…; say so instead of
# showing the raw ID.
_cloud_org_label() {
  case "$1" in
    org_user_*) printf 'Personal account' ;;
    "") printf '(unknown)' ;;
    *)
      # The team's name when the relay sent it; never the raw org ID
      if [[ -n "${2:-}" && "${2:-}" != "null" ]]; then
        printf 'Team: %s' "$2"
      else
        printf 'Team account'
      fi
      ;;
  esac
}

_cloud_logout() {
  local had=""
  if [[ -n "$(_fleet_cloud_token_get default 2>/dev/null)" ]]; then
    had="yes"
  fi
  _fleet_cloud_token_delete "default" >/dev/null 2>&1
  local key
  for key in token_ref token_id org_id org_name name; do
    global_config_set "cloud.${key}" 'null' >/dev/null 2>&1
  done
  if [[ -n "$had" ]]; then
    ok "Logged out. The token was removed from this machine."
    printf '  %bTo sign it out everywhere, use Access at cloud.getmuster.dev.%b\n' "$DIM" "$RESET"
  else
    info "Not logged in."
  fi
}

_cloud_status() {
  local json=false
  [[ "${1:-}" == "--json" ]] && json=true
  if [[ "$json" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/engine.sh"
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "read" || return 1
  fi
  local relay org name token base health_code
  relay=$(global_config_get "cloud.relay" 2>/dev/null)
  org=$(global_config_get "cloud.org_id" 2>/dev/null)
  name=$(global_config_get "cloud.name" 2>/dev/null)
  [[ "$relay" == "null" ]] && relay=""
  [[ "$org" == "null" ]] && org=""
  [[ "$name" == "null" ]] && name=""
  token=$(_fleet_cloud_token_get default 2>/dev/null)
  # CI / headless: a token from the environment counts as logged in
  local from_env=false
  if [[ -n "${MUSTER_CLOUD_TOKEN:-}" ]]; then
    token="$MUSTER_CLOUD_TOKEN"
    from_env=true
    [[ -n "${MUSTER_CLOUD_RELAY:-}" ]] && relay="$MUSTER_CLOUD_RELAY"
    [[ -n "${MUSTER_CLOUD_ORG:-}" ]] && org="$MUSTER_CLOUD_ORG"
    [[ -z "$org" ]] && org="env"
    [[ -z "$name" ]] && name="MUSTER_CLOUD_TOKEN"
  fi

  if [[ "$json" == "true" ]]; then
    local logged_in=false reachable=false tunnel=false tunnel_path=""
    [[ -n "$token" && -n "$org" ]] && logged_in=true
    if [[ "$from_env" == "true" && "$org" == "env" ]]; then org=""; fi
    [[ -z "$relay" ]] && relay="$MUSTER_CLOUD_DEFAULT_RELAY"
    base=$(_cloud_http_base "$relay")
    health_code=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' -H "$(_muster_client_header)" "${base}/healthz" 2>/dev/null)
    [[ "$health_code" == "200" ]] && reachable=true
    local outdated=false
    [[ "$health_code" == "426" ]] && outdated=true
    if _fleet_cloud_available; then
      tunnel=true
      tunnel_path=$(_fleet_cloud_bin)
    fi
    printf '{"logged_in":%s,"name":%s,"org_id":%s,"org":%s,"relay":%s,"relay_reachable":%s,"client_outdated":%s,"tunnel_installed":%s,"tunnel_path":%s}\n' \
      "$logged_in" "$(_json_str_or_null "$name")" "$(_json_str_or_null "$org")" "$(_json_str_or_null "$org")" \
      "$(_json_str "$base")" "$reachable" "$outdated" "$tunnel" "$(_json_str_or_null "$tunnel_path")"
    return 0
  fi

  echo ""
  if [[ "$from_env" == "true" ]]; then
    printf '  %b●%b Using MUSTER_CLOUD_TOKEN from the environment\n' "$GREEN" "$RESET"
  elif [[ -n "$token" && -n "$org" ]]; then
    printf '  %b●%b Logged in  %b%s%b\n' "$GREEN" "$RESET" "$DIM" "${name:-}" "$RESET"
    printf '  %bAccount:%b %s\n' "$DIM" "$RESET" "$(_cloud_org_label "$org" "$(global_config_get "cloud.org_name" 2>/dev/null)")"
  else
    printf '  %b○%b Not logged in  %b(run muster cloud login)%b\n' "$DIM" "$RESET" "$DIM" "$RESET"
  fi

  [[ -z "$relay" ]] && relay="$MUSTER_CLOUD_DEFAULT_RELAY"
  base=$(_cloud_http_base "$relay")
  health_code=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' -H "$(_muster_client_header)" "${base}/healthz" 2>/dev/null)
  if [[ "$health_code" == "200" ]]; then
    printf '  %bRelay:%b   %s %b(reachable)%b\n' "$DIM" "$RESET" "$base" "$GREEN" "$RESET"
  elif [[ "$health_code" == "426" ]]; then
    printf '  %bRelay:%b   %s %b(%s)%b\n' "$DIM" "$RESET" "$base" "$YELLOW" "$_CLOUD_REJECT_MSG" "$RESET"
  else
    printf '  %bRelay:%b   %s %b(unreachable)%b\n' "$DIM" "$RESET" "$base" "$RED" "$RESET"
  fi

  if _fleet_cloud_available; then
    printf '  %bTunnel:%b  %s\n' "$DIM" "$RESET" "$(_fleet_cloud_bin)"
  else
    printf '  %bTunnel:%b  %bnot installed%b %b(curl -fsSL https://getmuster.dev/fleet-cloud/install.sh | bash -s -- --tunnel)%b\n' \
      "$DIM" "$RESET" "$YELLOW" "$RESET" "$DIM" "$RESET"
  fi
  _cloud_status_activity "$token"
  echo ""
  [[ -n "$token" && -n "$org" ]]
}

# Print a QR code of a URL when qrencode is installed and stdout is a
# terminal. Never a hard dependency: silently does nothing otherwise.
_cloud_print_qr() {
  local url="$1"
  [[ -t 1 || -n "${MUSTER_FORCE_QR:-}" ]] || return 0
  has_cmd qrencode || return 0
  echo ""
  qrencode -t ansiutf8 -m 2 "$url" 2>/dev/null | sed 's/^/  /' || true
  echo ""
}

# ── muster cloud connect: pair this machine as a Fleet Cloud server ──

MUSTER_AGENT_INSTALL_URL="${MUSTER_AGENT_INSTALL_URL:-https://getmuster.dev/fleet-cloud/install.sh}"

# Path of the muster-agent binary, or nothing
_cloud_agent_bin() {
  if command -v muster-agent >/dev/null 2>&1; then
    command -v muster-agent
  elif [[ -x "$HOME/.muster/bin/muster-agent" ]]; then
    printf '%s' "$HOME/.muster/bin/muster-agent"
  fi
}

_cloud_confirm() {
  local prompt="$1" default="$2" ans=""
  if [[ "$default" == "y" ]]; then
    printf '  %s [Y/n] ' "$prompt"
  else
    printf '  %s [y/N] ' "$prompt"
  fi
  IFS= read -r ans || ans=""
  [[ -z "$ans" ]] && ans="$default"
  case "$ans" in
    y | Y | yes | YES | Yes) return 0 ;;
  esac
  return 1
}

# Service manager that install-service can use here: systemd, launchd or
# nothing (containers, WSL without systemd, minimal VMs).
# MUSTER_SERVICE_MANAGER overrides the detection (tests).
_cloud_service_manager() {
  if [[ -n "${MUSTER_SERVICE_MANAGER:-}" ]]; then
    [[ "$MUSTER_SERVICE_MANAGER" == "none" ]] || printf '%s' "$MUSTER_SERVICE_MANAGER"
    return 0
  fi
  if [[ "$(uname -s 2>/dev/null)" == "Darwin" ]] && command -v launchctl >/dev/null 2>&1; then
    printf 'launchd'
  elif command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
    printf 'systemd'
  fi
}

# No service manager: run `muster-agent run` in the background with a PID
# file and a log under ~/.muster. Returns 1 if it exits right away.
_cloud_agent_background() {
  local agent="$1" dir="$HOME/.muster" pid
  mkdir -p "$dir"
  pid=$(cat "$dir/muster-agent.pid" 2>/dev/null || true)
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    info "muster-agent is already running in the background (PID ${pid})"
    return 0
  fi
  nohup "$agent" run >> "$dir/muster-agent.log" 2>&1 < /dev/null &
  pid=$!
  printf '%s\n' "$pid" > "$dir/muster-agent.pid"
  sleep 1
  if ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$dir/muster-agent.pid"
    warn "muster-agent exited right away — see ${dir}/muster-agent.log"
    return 1
  fi
  ok "muster-agent running in the background (PID ${pid}, log ${dir}/muster-agent.log)"
  printf '  %bIt stops at reboot. To start it again then: muster-agent run, or add%b\n' "$DIM" "$RESET"
  printf '  %b"@reboot %s run" to crontab -e, or your process manager.%b\n' "$DIM" "$agent" "$RESET"
  return 0
}

# Kubeconfig the agent should use: the project's k8s.kubeconfig (top level,
# else the first service that sets one), else this shell's $KUBECONFIG.
# Printed with ~ expanded (systemd doesn't expand it). Empty when neither.
# Usage: _cloud_agent_kubeconfig [project_dir]
_cloud_agent_kubeconfig() {
  local project="${1:-}" kc="" cfg=""
  if [[ -n "$project" ]]; then
    if [[ -f "$project/muster.json" ]]; then
      cfg="$project/muster.json"
    elif [[ -f "$project/deploy.json" ]]; then
      cfg="$project/deploy.json"
    fi
  fi
  if [[ -n "$cfg" ]] && has_cmd jq; then
    kc=$(jq -r '(.k8s.kubeconfig? // "") as $t
      | if $t != "" then $t
        else ([(.services // {})[] | .k8s.kubeconfig? // empty | select(type == "string" and . != "")] | first // "")
        end' "$cfg" 2>/dev/null)
    [[ -n "$kc" ]] && kc=$(_k8s_expand_kubeconfig "$kc")
  fi
  [[ -z "$kc" ]] && kc="${KUBECONFIG:-}"
  printf '%s' "$kc"
}

# Give a systemd muster-agent service the kubeconfig (a drop-in with
# Environment=KUBECONFIG=…), so Fleet Cloud logs/status/deploys reach the
# cluster: systemd starts the agent with an empty environment.
# Writes it when the user agrees (or --yes); otherwise prints how.
# Usage: _cloud_agent_kubeconfig_dropin kubeconfig user_service(true|false) yes tty
_cloud_agent_kubeconfig_dropin() {
  local kc="$1" user_service="$2" yes="$3" tty="$4"
  [[ -n "$kc" ]] || return 0
  if [[ "$kc" == *[[:cntrl:]]* || "$kc" == *'"'* || "$kc" == *'\'* ]]; then
    warn "KUBECONFIG contains characters a systemd unit can't hold — set it for muster-agent by hand"
    return 0
  fi
  local dir sudo_cmd="" sysctl="systemctl"
  if [[ "$user_service" == "true" ]]; then
    dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/muster-agent.service.d"
    sysctl="systemctl --user"
  else
    dir="${MUSTER_SYSTEMD_DIR:-/etc/systemd/system}/muster-agent.service.d"
    if [[ "$(id -u 2>/dev/null)" != "0" && ! -w "$(dirname "$dir")" ]]; then
      has_cmd sudo && sudo_cmd="sudo"
    fi
  fi
  local file="${dir}/kubeconfig.conf"
  local body
  body=$(printf '[Service]\nEnvironment="KUBECONFIG=%s"\n' "$kc")
  echo ""
  info "muster-agent runs without your shell's environment, so it needs KUBECONFIG=${kc}"
  local doit=false
  if [[ "$yes" == "true" ]]; then
    doit=true
  elif [[ "$tty" == "true" ]]; then
    _cloud_confirm "Write ${file} for the agent?" y && doit=true
  fi
  if [[ "$doit" == "true" ]]; then
    local wrc=0
    if [[ -n "$sudo_cmd" ]]; then
      $sudo_cmd mkdir -p "$dir" && printf '%s\n' "$body" | $sudo_cmd tee "$file" >/dev/null || wrc=$?
    else
      mkdir -p "$dir" && printf '%s\n' "$body" > "$file" || wrc=$?
    fi
    if ((wrc == 0)); then
      # (tests point MUSTER_SYSTEMD_DIR / MUSTER_SERVICE_MANAGER at fakes)
      if [[ -z "${MUSTER_SYSTEMD_DIR:-}" && -z "${MUSTER_SERVICE_MANAGER:-}" ]]; then
        $sudo_cmd $sysctl daemon-reload >/dev/null 2>&1 || true
        $sudo_cmd $sysctl restart muster-agent >/dev/null 2>&1 || true
      fi
      ok "Wrote ${file} (KUBECONFIG for muster-agent)"
      [[ -r "${kc%%:*}" ]] || warn "${kc%%:*} isn't readable by you — make sure the agent's user can read it"
      return 0
    fi
    warn "Couldn't write ${file}"
  fi
  printf '  %bTo give it to the agent, create %s with:%b\n' "$DIM" "$file" "$RESET"
  printf '%s\n' "$body" | while IFS= read -r l; do printf '      %s\n' "$l"; done
  if [[ "$user_service" == "true" ]]; then
    printf '  %bthen: systemctl --user daemon-reload && systemctl --user restart muster-agent%b\n' "$DIM" "$RESET"
  else
    printf '  %bthen: sudo systemctl daemon-reload && sudo systemctl restart muster-agent%b\n' "$DIM" "$RESET"
  fi
  return 0
}

_cloud_connect() {
  local name="" project="" relay="" service="" yes=false update=false user_service=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name) name="${2:-}"; shift 2 ;;
      --name=*) name="${1#--name=}"; shift ;;
      --project) project="${2:-}"; shift 2 ;;
      --project=*) project="${1#--project=}"; shift ;;
      --relay) relay="${2:-}"; shift 2 ;;
      --relay=*) relay="${1#--relay=}"; shift ;;
      --service) service="yes"; shift ;;
      --no-service) service="no"; shift ;;
      --user-service) service="yes"; user_service=true; shift ;;
      --update) update=true; shift ;;
      -y | --yes) yes=true; shift ;;
      -h | --help)
        echo "Usage: muster cloud connect [flags]"
        echo ""
        echo "Pair this server with your Fleet Cloud account. Installs muster-agent if"
        echo "needed, prints a short code and QR to approve at cloud.getmuster.dev/pair,"
        echo "then offers to run the agent as a background service."
        echo ""
        echo "Flags:"
        echo "  --name <name>      Server name shown in Fleet Cloud (default: hostname)"
        echo "  --project <dir>    Project directory the agent deploys (default: current"
        echo "                     directory when it has a muster.json)"
        echo "  --relay <url>      Relay URL (self-hosted relays)"
        echo "  --service          Install the system service (systemd/launchd; uses sudo)."
        echo "                     Without systemd/launchd: run it in the background"
        echo "  --user-service     Install a per-user service instead (no sudo)"
        echo "  --no-service       Don't install a service"
        echo "  --update           Reinstall muster-agent even if it is installed"
        echo "  --yes, -y          Don't ask before installing muster-agent. Without"
        echo "                     systemd/launchd it also starts the agent in the"
        echo "                     background (~/.muster/muster-agent.log)"
        return 0
        ;;
      *)
        _unknown_flag "$1" cloud
        return 1
        ;;
    esac
  done

  local tty=false
  [[ -t 0 && -t 1 ]] && tty=true

  # 1. muster-agent
  local agent
  agent=$(_cloud_agent_bin)
  # Agents before v0.4.0 have no `pair` command ("unknown command: pair")
  local probe=""
  [[ -n "$agent" && "$update" != "true" ]] && probe=$("$agent" pair --help 2>&1 </dev/null)
  if [[ "$probe" == *"nknown command"* ]]; then
    info "This muster-agent is too old to pair with a code (needs v0.4.0 or newer)."
    update=true
  fi
  if [[ -z "$agent" || "$update" == "true" ]]; then
    if [[ -z "$agent" ]]; then
      info "muster-agent is not installed on this server."
    fi
    if [[ "$yes" != "true" ]]; then
      if [[ "$tty" == "true" ]]; then
        _cloud_confirm "Install the latest muster-agent now (from ${MUSTER_AGENT_INSTALL_URL})?" y || {
          info "Cancelled. Install it yourself with:"
          printf '    curl -fsSL %s | bash -s -- --agent\n' "$MUSTER_AGENT_INSTALL_URL"
          return 1
        }
      else
        err "muster-agent is required. Re-run with --yes to install it, or install it with:"
        printf '    curl -fsSL %s | bash -s -- --agent --yes\n' "$MUSTER_AGENT_INSTALL_URL"
        return 1
      fi
    fi
    if ! has_cmd curl; then
      err "curl is required to install muster-agent"
      return 1
    fi
    info "Installing muster-agent..."
    local ilog rc=0
    ilog=$(curl -fsSL "$MUSTER_AGENT_INSTALL_URL" 2>&1 | bash -s -- --agent --yes 2>&1) || rc=$?
    agent=$(_cloud_agent_bin)
    if ((rc != 0)) || [[ -z "$agent" ]]; then
      err "Installing muster-agent failed"
      printf '%s\n' "$ilog" | tail -5 | while IFS= read -r l; do printf '    %b%s%b\n' "$DIM" "$l" "$RESET"; done
      return 1
    fi
    ok "muster-agent installed (${agent})"
  fi

  # 2. Project directory
  if [[ -z "$project" ]]; then
    if [[ -f "$PWD/muster.json" || -f "$PWD/deploy.json" ]]; then
      project="$PWD"
    elif [[ "$tty" == "true" ]]; then
      printf '  Project directory on this server %b(Enter to skip)%b: ' "$DIM" "$RESET"
      IFS= read -r project || project=""
    fi
  fi
  if [[ -n "$project" ]]; then
    project="${project/#\~/$HOME}"
    if [[ ! -d "$project" ]]; then
      err "Project directory not found: ${project}"
      return 1
    fi
    project="$(cd "$project" && pwd)"
    if [[ ! -f "$project/muster.json" && ! -f "$project/deploy.json" ]]; then
      warn "No muster.json in ${project} (run muster setup there before deploying)"
    fi
  fi

  # 3. Pair (the agent prints the code + QR and waits for approval)
  local pair_args=()
  [[ -n "$name" ]] && pair_args[${#pair_args[@]}]="--name" && pair_args[${#pair_args[@]}]="$name"
  [[ -n "$project" ]] && pair_args[${#pair_args[@]}]="--project" && pair_args[${#pair_args[@]}]="$project"
  [[ -n "$relay" ]] && pair_args[${#pair_args[@]}]="--relay" && pair_args[${#pair_args[@]}]="$relay"
  echo ""
  local prc=0
  "$agent" pair "${pair_args[@]+"${pair_args[@]}"}" || prc=$?
  if ((prc == 130)); then
    echo ""
    info "Cancelled."
    return 130
  fi
  if ((prc != 0)); then
    echo ""
    err "Pairing did not complete (muster-agent exit code ${prc})"
    printf '  %bRun muster cloud connect again to get a new code.%b\n' "$DIM" "$RESET"
    return 1
  fi
  echo ""
  ok "Paired with Fleet Cloud"

  # 4. Keep the agent running: a service, or (no systemd/launchd) a
  # background process
  local manager
  manager=$(_cloud_service_manager)
  if [[ -z "$service" ]]; then
    if [[ "$tty" == "true" ]]; then
      local q="Run muster-agent as a background service (starts at boot)?"
      [[ -z "$manager" ]] && q="No systemd or launchd here. Start muster-agent in the background now?"
      if _cloud_confirm "$q" y; then
        service="yes"
      else
        service="no"
      fi
    elif [[ "$yes" == "true" && -z "$manager" ]]; then
      # --yes without a terminal or a service manager (containers, minimal
      # VMs): start the agent in the background like the interactive
      # answer would, so scripted setups come online (issue #26)
      service="yes"
    else
      service="no"
    fi
  fi
  local running=false
  if [[ "$service" == "yes" && -z "$manager" ]]; then
    info "No systemd or launchd on this server, so no boot service."
    _cloud_agent_background "$agent" && running=true
  elif [[ "$service" == "yes" ]]; then
    local src=0
    if [[ "$user_service" == "true" ]]; then
      "$agent" install-service --user || src=$?
    elif [[ "$(id -u 2>/dev/null)" == "0" ]]; then
      "$agent" install-service || src=$?
    elif has_cmd sudo; then
      info "Installing the system service (needs sudo)"
      sudo "$agent" install-service || src=$?
    else
      "$agent" install-service --user || src=$?
      user_service=true
    fi
    if ((src == 0)); then
      running=true
      ok "muster-agent service installed"
      # Kubernetes: systemd gives the agent no KUBECONFIG (k3s's default
      # /etc/rancher/k3s/k3s.yaml is root-only) — offer a drop-in
      if [[ "$manager" == "systemd" ]]; then
        _cloud_agent_kubeconfig_dropin "$(_cloud_agent_kubeconfig "$project")" "$user_service" "$yes" "$tty"
      fi
    else
      warn "Service install failed — starting muster-agent in the background instead."
      printf '  %bFor a boot service later: muster-agent install-service --user%b\n' "$DIM" "$RESET"
      _cloud_agent_background "$agent" && running=true
    fi
  else
    printf '  %bStart the agent with: muster-agent run   (or muster-agent install-service)%b\n' "$DIM" "$RESET"
  fi

  # 5. Only call it online once the agent says it is connected
  local vrc=1
  if [[ "$running" == "true" ]]; then
    local waited=0
    while ((waited < ${MUSTER_CONNECT_WAIT:-15})); do
      vrc=0
      "$agent" status --connected >/dev/null 2>&1 || vrc=$?
      ((vrc == 0 || vrc == 2)) && break
      sleep 1
      waited=$((waited + 1))
    done
  else
    # Maybe it already runs (an earlier service)
    "$agent" status --connected >/dev/null 2>&1 && vrc=0
  fi
  echo ""
  if ((vrc == 0)); then
    ok "Agent connected to Fleet Cloud"
    printf '  %bThis server now shows up under Servers at cloud.getmuster.dev.%b\n' "$DIM" "$RESET"
  elif ((vrc == 2)); then
    info "Couldn't check the connection with this muster-agent version (muster-agent status)."
    printf '  %bThe server shows up under Servers at cloud.getmuster.dev once the agent connects.%b\n' "$DIM" "$RESET"
  elif [[ "$running" == "true" ]]; then
    warn "The agent hasn't connected yet. Check: muster-agent status"
    printf '  %bThe server shows as offline in Fleet Cloud until it connects.%b\n' "$DIM" "$RESET"
  else
    warn "Paired, but muster-agent isn't running, so this server shows as offline."
    printf '  %bStart it with: muster-agent run   (or muster cloud connect --service)%b\n' "$DIM" "$RESET"
  fi
  echo ""
}

# ── Deploy activity + alerts (Muster Pro) ──

# "Activity:" line for muster cloud status
_cloud_status_activity() {
  local token="$1" why queued state
  why=$(_activity_disabled_reason)
  queued=$(_activity_queue_count)
  if [[ -n "$why" ]]; then
    state="${DIM}off${RESET} ${DIM}(${why})${RESET}"
  elif [[ -z "$token" ]]; then
    state="${DIM}off (not logged in)${RESET}"
  else
    state="${GREEN}on${RESET} ${DIM}(muster settings --global cloud.activity off to stop)${RESET}"
  fi
  printf '  %bActivity:%b %b\n' "$DIM" "$RESET" "$state"
  if [[ "$queued" != "0" ]]; then
    printf '  %bQueued:%b   %s event(s) waiting to send\n' "$DIM" "$RESET" "$queued"
  fi
}

# GET/POST against the dashboard API with the CLI token. The token goes to
# curl on stdin (-K -), never in argv. Sets _CLOUD_HTTP_STATUS/_CLOUD_HTTP_BODY.
# Usage: _cloud_api METHOD path [json_body]
_cloud_api() {
  local method="$1" path="$2" body="${3:-}" tok out
  tok=$(_activity_token)
  _CLOUD_HTTP_STATUS="401"
  _CLOUD_HTTP_BODY='{"error":"not_logged_in"}'
  [[ -n "$tok" ]] || return 1
  local args=(-sS --connect-timeout 5 --max-time 20 -w '\n%{http_code}' -K -
    -H "$(_muster_client_header)" -H 'Accept: application/json' -X "$method")
  if [[ -n "$body" ]]; then
    args[${#args[@]}]="-H"
    args[${#args[@]}]="Content-Type: application/json"
    args[${#args[@]}]="--data-binary"
    args[${#args[@]}]="$body"
  fi
  if ! out=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" |
    curl "${args[@]}" "$(_activity_api_base)${path}" 2>/dev/null); then
    _CLOUD_HTTP_STATUS="000"
    _CLOUD_HTTP_BODY=""
    return 1
  fi
  _CLOUD_HTTP_STATUS="${out##*$'\n'}"
  _CLOUD_HTTP_BODY="${out%$'\n'*}"
  [[ "$_CLOUD_HTTP_STATUS" == 2?? ]]
}

# Explain a failed dashboard API call. Usage: _cloud_api_error json feature
#   feature: activity | alerts
_cloud_api_error() {
  local json="$1" feature="$2" code msg hint="" upgrade=""
  code=$(printf '%s' "$_CLOUD_HTTP_BODY" | jq -r '.error // empty' 2>/dev/null)
  case "$_CLOUD_HTTP_STATUS" in
    000)
      code="network_error"
      msg="Can't reach Fleet Cloud at $(_activity_api_base)"
      ;;
    401 | 403)
      [[ -z "$code" || "$code" == "unauthorized" ]] && code="not_logged_in"
      msg="Not signed in to Fleet Cloud (or the token was revoked)"
      hint="Run: muster cloud login"
      ;;
    402)
      code="pro_required"
      upgrade=$(printf '%s' "$_CLOUD_HTTP_BODY" | jq -r '.upgrade_url // empty' 2>/dev/null)
      [[ "$upgrade" == https://* ]] || upgrade="$(_activity_api_base)/billing"
      if [[ "$feature" == "alerts" ]]; then
        msg="Alerts are part of Muster Pro"
      else
        msg="Activity history is part of Muster Pro"
      fi
      hint="Upgrade at ${upgrade}"
      ;;
    404 | 501)
      code="not_available"
      msg="This Fleet Cloud server doesn't support ${feature} yet"
      hint="Nothing to do on this machine; it will work once the server side is live."
      ;;
    *)
      [[ -z "$code" ]] && code="http_${_CLOUD_HTTP_STATUS}"
      msg=$(printf '%s' "$_CLOUD_HTTP_BODY" | jq -r '.message // empty' 2>/dev/null | head -c 300)
      [[ -z "$msg" ]] && msg="Fleet Cloud returned HTTP ${_CLOUD_HTTP_STATUS}"
      ;;
  esac
  if [[ "$json" == "true" ]]; then
    jq -nc --arg e "$code" --arg m "$msg" --arg h "$hint" --arg u "$upgrade" --arg s "$_CLOUD_HTTP_STATUS" \
      '{error: $e, message: $m, http_status: ($s | tonumber? // 0)}
       + (if $h != "" then {hint: $h} else {} end) + (if $u != "" then {upgrade_url: $u} else {} end)'
  else
    if [[ "$code" == "pro_required" || "$code" == "not_available" ]]; then
      info "$msg"
    else
      err "$msg"
    fi
    [[ -n "$hint" ]] && printf '  %b%s%b\n' "$DIM" "$hint" "$RESET"
  fi
  return 1
}

_cloud_activity() {
  local json=false limit=20
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --json) json=true; shift ;;
      --limit) limit="${2:-}"; shift 2 2>/dev/null || shift ;;
      --limit=*) limit="${1#--limit=}"; shift ;;
      -h | --help)
        echo "Usage: muster cloud activity [--json] [--limit N]"
        echo ""
        echo "Recent deploy activity reported to your Fleet Cloud account (all"
        echo "machines and CI runs), newest first. --limit 1-200 (default 20)."
        return 0
        ;;
      *)
        err "Unknown flag: $1"
        echo "Run 'muster cloud activity --help' for usage."
        return 1
        ;;
    esac
  done
  if ! [[ "$limit" =~ ^[0-9]+$ ]] || ((limit < 1 || limit > 200)); then
    if [[ "$json" == "true" ]]; then
      printf '{"error":"usage","message":"--limit must be a number from 1 to 200"}\n'
    else
      err "--limit must be a number from 1 to 200"
    fi
    return 1
  fi
  if [[ "$json" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/engine.sh"
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "read" || return 1
  fi
  if ! has_cmd curl || ! has_cmd jq; then
    err "muster cloud activity needs curl and jq"
    return 1
  fi

  if ! _cloud_api GET "/api/activity?limit=${limit}"; then
    _cloud_api_error "$json" activity
    return 1
  fi
  if ! printf '%s' "$_CLOUD_HTTP_BODY" | jq -e '.events | type == "array"' >/dev/null 2>&1; then
    _CLOUD_HTTP_STATUS="502"
    _CLOUD_HTTP_BODY='{"message":"Unexpected response from Fleet Cloud"}'
    _cloud_api_error "$json" activity
    return 1
  fi
  if [[ "$json" == "true" ]]; then
    printf '%s' "$_CLOUD_HTTP_BODY" | jq -c '{events: .events, next_cursor: (.next_cursor // null)}'
    return 0
  fi

  local n
  n=$(printf '%s' "$_CLOUD_HTTP_BODY" | jq '.events | length')
  echo ""
  if [[ "$n" == "0" ]]; then
    printf '  %bNo activity yet. Deploys show up here once this machine is signed in.%b\n' "$DIM" "$RESET"
    echo ""
    return 0
  fi
  # ts  action  result  project  services  who/where
  printf '%s' "$_CLOUD_HTTP_BODY" | jq -r '.events[] |
    [ (.ts // "" | sub("T"; " ") | sub("(\\.[0-9]+)?(Z|[+-][0-9:]+)$"; "") | .[0:16]),
      (.action // "?"), (.result // "?"), (.project // "-"),
      ([.services[]? | .name + (if .version then "@" + .version else "" end)] | join(", ") | if . == "" then "-" else .[0:60] end),
      ((.actor // "?") + " via " + (.source // "?") + (if .server then " on " + .server else "" end)) ] | @tsv' |
    while IFS=$'\t' read -r ts action result project svcs who; do
      local color="$GREEN" mark="✓"
      case "$result" in
        failed) color="$RED"; mark="✗" ;;
        cancelled) color="$YELLOW"; mark="!" ;;
        paused) color="$YELLOW"; mark="‖" ;;
      esac
      printf '  %b%s%b %b%s%b  %-8s %-14s %s\n' "$color" "$mark" "$RESET" "$DIM" "$ts" "$RESET" "$action" "$project" "$svcs"
      printf '      %b%s · %s%b\n' "$DIM" "$result" "$who" "$RESET"
    done
  echo ""
}

_cloud_notify() {
  local sub="${1:-}"
  shift 2>/dev/null || true
  case "$sub" in
    test) _cloud_notify_test "$@" ;;
    "" | -h | --help | help)
      echo "Usage: muster cloud notify test [--json]"
      echo ""
      echo "Ask Fleet Cloud to send a test alert to every alert channel set up"
      echo "for your account (Slack, Discord, webhooks). Muster Pro."
      [[ -z "$sub" ]] && return 1
      return 0
      ;;
    *)
      err "Unknown notify command: ${sub}"
      echo "Usage: muster cloud notify test [--json]"
      return 1
      ;;
  esac
}

_cloud_notify_test() {
  local json=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --json) json=true; shift ;;
      *)
        err "Unknown flag: $1"
        return 1
        ;;
    esac
  done
  if [[ "$json" == "true" ]]; then
    source "$MUSTER_ROOT/lib/core/engine.sh"
    source "$MUSTER_ROOT/lib/core/auth.sh"
    _json_auth_gate "deploy" || return 1
  fi
  if ! has_cmd curl || ! has_cmd jq; then
    err "muster cloud notify needs curl and jq"
    return 1
  fi
  local body
  body=$(jq -nc --arg h "$(_activity_hostname)" '{v: 1, host: $h}')
  if ! _cloud_api POST "/api/alerts/test" "$body"; then
    local code
    code=$(printf '%s' "$_CLOUD_HTTP_BODY" | jq -r '.error // empty' 2>/dev/null)
    if [[ "$code" == "no_channels" ]]; then
      if [[ "$json" == "true" ]]; then
        jq -nc --arg u "$(_activity_api_base)/alerts" '{error: "no_channels", message: "No alert channels are set up", hint: ("Add one at " + $u)}'
      else
        info "No alert channels are set up yet."
        printf '  %bAdd one at %s/alerts%b\n' "$DIM" "$(_activity_api_base)" "$RESET"
      fi
      return 1
    fi
    _cloud_api_error "$json" alerts
    return 1
  fi
  if [[ "$json" == "true" ]]; then
    printf '%s' "$_CLOUD_HTTP_BODY" | jq -c '{ok: (.ok // true), channels: (.channels // [])}' 2>/dev/null ||
      printf '{"ok":true,"channels":[]}\n'
    return 0
  fi
  local n
  n=$(printf '%s' "$_CLOUD_HTTP_BODY" | jq '.channels // [] | length' 2>/dev/null)
  ok "Test alert sent"
  if [[ "${n:-0}" != "0" ]]; then
    printf '%s' "$_CLOUD_HTTP_BODY" | jq -r '.channels[] | [(.type // "?"), (.name // ""), (if .ok == false then "failed: " + (.error // "unknown") else "sent" end)] | @tsv' |
      while IFS=$'\t' read -r type name state; do
        printf '  %b•%b %s %s %b(%s)%b\n' "$ACCENT" "$RESET" "$type" "$name" "$DIM" "$state" "$RESET"
      done
  fi
}
