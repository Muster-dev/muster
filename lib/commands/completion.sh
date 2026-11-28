#!/usr/bin/env bash
# muster/lib/commands/completion.sh — shell completion for bash, zsh and fish
#
#   muster completion bash|zsh|fish        print the completion script
#   muster completion --list <kind> [cmd]  what the scripts ask for at TAB time:
#       commands | subcommands <cmd> | flags <cmd> | services | servers | envs
#
# The scripts are small and static; everything project-specific (services,
# fleet servers, env names) and every flag list comes from --list at TAB time,
# so new commands and flags show up without regenerating anything.

# Subcommands per command (first word after the command)
_completion_subcommands() {
  case "$1" in
    fleet) echo "init add remove pair list test group ungroup deploy status rollback logs restart history sync edit setup-user keygen trust-key list-keys revoke-key install-agent agent-status remove-agent setup skill" ;;
    group) echo "list create delete add remove rename edit reorder deploy status" ;;
    cloud) echo "login logout status connect" ;;
    trust) echo "requests accept reject trusted revoke identity" ;;
    env) echo "init set get unset list diff edit history check pull example codegen keygen recipient rekey guard" ;;
    flag | flags) echo "list get set toggle unset reset" ;;
    rollout) echo "status" ;;
    ci) echo "init env run" ;;
    mcp) echo "install doctor serve tools" ;;
    hooks) echo "verify approve status lock unlock" ;;
    skill) echo "add create remove list run configure enable disable marketplace" ;;
    auth) echo "create list revoke verify" ;;
    addon) echo "add remove list" ;;
    completion) echo "bash zsh fish" ;;
    help) _completion_commands ;;
  esac
}

# Words that complete the argument after "<cmd> <sub>"
#   service | server | env | <literal word list> | "" (nothing special)
_completion_arg_kind() {
  local cmd="$1" sub="${2:-}"
  case "$cmd" in
    deploy | logs | rollback | restart | history | diff | explain | why | promote | abort | dev) echo "service" ;;
    rollout) [[ "$sub" == "status" ]] && echo "service" ;;
    hooks) case "$sub" in approve | verify | lock | unlock) echo "service" ;; esac ;;
    fleet)
      case "$sub" in
        test | deploy | status | rollback | logs | restart | history | sync | remove | edit | pair | setup-user | trust-key | list-keys | revoke-key | install-agent | agent-status | remove-agent) echo "server" ;;
      esac
      ;;
    ci) case "$sub" in init) echo "github gitlab" ;; run) echo "deploy rollback restart status fleet-deploy fleet-rollback fleet-restart fleet-status" ;; esac ;;
    mcp) [[ "$sub" == "install" ]] && echo "claude claude-desktop cursor vscode" ;;
    env) case "$sub" in codegen) echo "ts py go all" ;; diff | check | list | pull | edit) echo "env" ;; recipient) echo "list add remove sync" ;; guard) echo "install check" ;; esac ;;
  esac
}

# Top-level commands, from the router (same source as did-you-mean)
_completion_commands() {
  _suggest_commands | grep -vxE 'why|flags' | tr '\n' ' '
}

_completion_list() {
  local kind="${1:-}" cmd="${2:-}"
  case "$kind" in
    commands) _completion_commands; echo ;;
    subcommands) _completion_subcommands "$cmd" ;;
    argkind) _completion_arg_kind "$cmd" "${3:-}" ;;
    flags)
      [[ -z "$cmd" ]] && { echo "--help --version --quiet --verbose --minimal --no-verify"; return 0; }
      _suggest_flags_for "$cmd" | tr '\n' ' '
      echo
      ;;
    services)
      find_config >/dev/null 2>&1 || return 0
      load_config >/dev/null 2>&1 || return 0
      config_services 2>/dev/null | tr '\n' ' '
      echo
      ;;
    servers)
      source "$MUSTER_ROOT/lib/core/fleet.sh" 2>/dev/null || return 0
      # shellcheck disable=SC2034  # read by fleet_load_config
      CONFIG_FILE=$(find_config 2>/dev/null) || CONFIG_FILE=""
      fleet_load_config >/dev/null 2>&1 || return 0
      { fleet_machines; fleet_groups; } 2>/dev/null | sort -u | tr '\n' ' '
      echo
      ;;
    envs)
      local root d f n
      root=$(find_config 2>/dev/null) || return 0
      d="$(dirname "$root")/.muster/env"
      [[ -d "$d" ]] || return 0
      for f in "$d"/*.config "$d"/*.secrets "$d"/*.flags.json; do
        [[ -f "$f" ]] || continue
        n="${f##*/}"; n="${n%%.*}"
        printf '%s\n' "$n"
      done | sort -u | tr '\n' ' '
      echo
      ;;
    *)
      err "Unknown list: ${kind} (commands, subcommands, flags, services, servers, envs)"
      return 1
      ;;
  esac
}

_completion_usage() {
  echo "Usage: muster completion bash|zsh|fish"
  echo ""
  echo "Print a shell completion script for commands, subcommands, flags,"
  echo "services (from muster.json), fleet servers and env names."
  echo ""
  echo "Install:"
  echo "  bash   echo 'eval \"\$(muster completion bash)\"' >> ~/.bashrc"
  echo "  zsh    echo 'eval \"\$(muster completion zsh)\"' >> ~/.zshrc  (after compinit)"
  echo "         or: muster completion zsh > \"\${fpath[1]}/_muster\""
  echo "  fish   muster completion fish > ~/.config/fish/completions/muster.fish"
  echo ""
  echo "Services, fleet servers and flags are looked up when you press TAB, so"
  echo "the script never needs regenerating."
}

cmd_completion() {
  case "${1:-}" in
    bash) _completion_bash ;;
    zsh) _completion_zsh ;;
    fish) _completion_fish ;;
    --list) shift; _completion_list "$@" ;;
    -h | --help | help) _completion_usage ;;
    "") _completion_usage; return 1 ;;
    *)
      _unknown_command completion "$1" bash zsh fish
      return 1
      ;;
  esac
}

# ── bash (3.2+) ──
_completion_bash() {
  cat <<'BASH'
# muster bash completion — generated by `muster completion bash`
__muster_q() { MUSTER_NO_VERIFY=true command muster completion --list "$@" 2>/dev/null; }
__muster_cached() {
  # One lookup per shell session for commands/subcommands/flags
  local key="$*"
  key="__muster_c_${key//[^a-zA-Z0-9]/_}"
  if eval "[[ -z \${$key+x} ]]"; then
    eval "$key=\$(__muster_q \"\$@\")"
  fi
  eval "printf '%s' \"\${$key}\""
}
_muster() {
  local cur cmd sub words kind i
  cur="${COMP_WORDS[COMP_CWORD]}"
  COMPREPLY=()
  # First non-flag word = command, second = subcommand
  cmd="" sub=""
  for (( i = 1; i < COMP_CWORD; i++ )); do
    case "${COMP_WORDS[i]}" in
      -*) ;;
      *) if [[ -z "$cmd" ]]; then cmd="${COMP_WORDS[i]}"; elif [[ -z "$sub" ]]; then sub="${COMP_WORDS[i]}"; fi ;;
    esac
  done
  if [[ "$cur" == -* ]]; then
    words=$(__muster_cached flags "$cmd")
  elif [[ "${COMP_WORDS[COMP_CWORD-1]}" == "--server" ]]; then
    words=$(__muster_q servers)
  elif [[ "${COMP_WORDS[COMP_CWORD-1]}" == "--strategy" ]]; then
    words="rolling blue-green canary"
  elif [[ "${COMP_WORDS[COMP_CWORD-1]}" == "--env" ]]; then
    words=$(__muster_q envs)
  elif [[ -z "$cmd" ]]; then
    words=$(__muster_cached commands)
  else
    words=""
    if [[ -z "$sub" ]]; then
      words=$(__muster_cached subcommands "$cmd")
    fi
    kind=$(__muster_cached argkind "$cmd" "$sub")
    case "$kind" in
      service) words="$words $(__muster_q services)" ;;
      server) [[ -n "$sub" ]] && words="$words $(__muster_q servers)" ;;
      env) [[ -n "$sub" ]] && words="$words $(__muster_q envs)" ;;
      "") ;;
      *) [[ -n "$sub" ]] && words="$words $kind" ;;
    esac
  fi
  COMPREPLY=( $(compgen -W "$words" -- "$cur") )
}
complete -o default -F _muster muster
BASH
}

# ── zsh ──
_completion_zsh() {
  cat <<'ZSH'
#compdef muster
# muster zsh completion — generated by `muster completion zsh`
__muster_q() { MUSTER_NO_VERIFY=true command muster completion --list "$@" 2>/dev/null; }
typeset -gA __muster_cache
__muster_cached() {
  local key="$*"
  if (( ! ${+__muster_cache[$key]} )); then
    __muster_cache[$key]="$(__muster_q "$@")"
  fi
  print -r -- "${__muster_cache[$key]}"
}
_muster() {
  local cmd sub kind prev="${words[CURRENT-1]}" w
  local -a cands
  local i
  for (( i = 2; i < CURRENT; i++ )); do
    w="${words[i]}"
    [[ "$w" == -* ]] && continue
    if [[ -z "$cmd" ]]; then cmd="$w"; elif [[ -z "$sub" ]]; then sub="$w"; fi
  done
  if [[ "$PREFIX" == -* ]]; then
    cands=(${=$(__muster_cached flags "$cmd")})
    compadd -a cands
    return
  fi
  case "$prev" in
    --server) cands=(${=$(__muster_q servers)}); compadd -a cands; return ;;
    --strategy) compadd rolling blue-green canary; return ;;
    --env) cands=(${=$(__muster_q envs)}); compadd -a cands; return ;;
  esac
  if [[ -z "$cmd" ]]; then
    cands=(${=$(__muster_cached commands)})
    compadd -a cands
    return
  fi
  cands=()
  [[ -z "$sub" ]] && cands=(${=$(__muster_cached subcommands "$cmd")})
  kind="$(__muster_cached argkind "$cmd" "$sub")"
  case "$kind" in
    service) cands+=(${=$(__muster_q services)}) ;;
    server) [[ -n "$sub" ]] && cands+=(${=$(__muster_q servers)}) ;;
    env) [[ -n "$sub" ]] && cands+=(${=$(__muster_q envs)}) ;;
    "") ;;
    *) [[ -n "$sub" ]] && cands+=(${=kind}) ;;
  esac
  if (( ${#cands} )); then
    compadd -a cands
  else
    _files
  fi
}
if [[ "$funcstack[1]" == "_muster" ]]; then
  _muster "$@"
else
  compdef _muster muster
fi
ZSH
}

# ── fish ──
_completion_fish() {
  cat <<'FISH'
# muster fish completion — generated by `muster completion fish`
function __muster_q
    env MUSTER_NO_VERIFY=true muster completion --list $argv 2>/dev/null | string split ' ' | string match -rv '^$'
end
function __muster_args
    # command and subcommand typed so far (non-flag words)
    set -l toks (commandline -opc)
    set -e toks[1]
    string match -rv '^-' -- $toks
end
function __muster_complete
    set -l cur (commandline -ct)
    set -l toks (commandline -opc)
    set -l prev $toks[-1]
    set -l args (__muster_args)
    switch $prev
        case --server
            __muster_q servers; return
        case --strategy
            printf '%s\n' rolling blue-green canary; return
        case --env
            __muster_q envs; return
    end
    if string match -q -- '-*' $cur
        __muster_q flags $args[1]
        return
    end
    if test (count $args) -eq 0
        __muster_q commands
        return
    end
    set -l sub ''
    test (count $args) -ge 2; and set sub $args[2]
    test -z "$sub"; and __muster_q subcommands $args[1]
    set -l kind (__muster_q argkind $args[1] $sub)
    switch "$kind"
        case service
            __muster_q services
        case server
            test -n "$sub"; and __muster_q servers
        case env
            test -n "$sub"; and __muster_q envs
        case ''
        case '*'
            test -n "$sub"; and printf '%s\n' $kind
    end
end
complete -c muster -f -a '(__muster_complete)'
FISH
}
