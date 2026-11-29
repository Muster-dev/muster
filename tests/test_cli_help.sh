#!/usr/bin/env bash
# tests/test_cli_help.sh — every routed command has --help and is listed in
# `muster --help`; help fits 80 columns; consistent errors; shell completion.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test_helpers.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" MUSTER_NO_VERIFY=true NO_COLOR=1
mkdir -p "$HOME"
M="$MUSTER_ROOT/bin/muster"

# Every command the router knows (same list did-you-mean uses)
source "$MUSTER_ROOT/lib/core/colors.sh"
source "$MUSTER_ROOT/lib/core/suggest.sh"
_cmds=$(_suggest_commands)

# Aliases documented next to their main command
_is_alias() { case "$1" in init | why | flags | help) return 0 ;; esac; return 1; }

# ────────────────────────────────────────
echo "  muster --help"
# ────────────────────────────────────────
top=$("$M" --help 2>&1); rc=$?
_test_eq "muster --help exits 0" "0" "$rc"
_test_contains "shows the version" "v$(sed -n 's/^MUSTER_VERSION="\(.*\)"/\1/p' "$M")" "$top"
for sec in "Deploy" "Rollouts" "Fleet & Cloud" "Env & Flags" "Assistant & AI" "CI & MCP" "Project" "Settings" "Examples"; do
  _test_contains "section: ${sec}" "
${sec}
" "$top"
done
missing=""
for c in $_cmds; do
  _is_alias "$c" && continue
  printf '%s\n' "$top" | grep -qE "^  ${c} " || missing="${missing} ${c}"
done
_test_eq "every routed command is listed in muster --help" "" "${missing# }"
long=$(printf '%s\n' "$top" | awk 'length($0) > 80' | head -3)
_test_eq "muster --help fits 80 columns" "" "$long"
_test_not_contains "no 'machine' wording" "machine" "$(printf '%s' "$top" | grep -iv 'this machine')"
_test_eq "muster help deploy = muster deploy --help" "$("$M" deploy --help 2>&1)" "$("$M" help deploy 2>&1)"

# ────────────────────────────────────────
echo ""
echo "  muster <command> --help (outside a project, no TTY)"
# ────────────────────────────────────────
mkdir -p "$TMP/empty"
cd "$TMP/empty"
bad="" wide=""
for c in $_cmds; do
  [[ "$c" == "help" ]] && continue
  out=$("$M" "$c" --help </dev/null 2>&1); rc=$?
  if [[ $rc -ne 0 ]] || ! printf '%s' "$out" | grep -qi "usage"; then
    bad="${bad} ${c}(rc=${rc})"
  fi
  printf '%s\n' "$out" | awk 'length($0) > 80 {f=1} END {exit !f}' && wide="${wide} ${c}"
done
_test_eq "every command's --help exits 0 and prints Usage" "" "${bad# }"
_test_eq "every command's --help fits 80 columns" "" "${wide# }"
out=$("$M" update --help </dev/null 2>&1)
_test_not_contains "update --help doesn't check for updates" "Checking" "$out"

# ────────────────────────────────────────
echo ""
echo "  Errors: did-you-mean + Try line"
# ────────────────────────────────────────
PROJ="$TMP/proj"
mkdir -p "$PROJ/.muster/hooks/api" "$PROJ/.muster/hooks/worker"
cat > "$PROJ/muster.json" <<'JSON'
{"project":"p","services":{"api":{"name":"API"},"worker":{"name":"Worker"}},"deploy_order":["api","worker"]}
JSON
cd "$PROJ"
_err() { "$M" "$@" </dev/null 2>&1; }
out=$(_err deplyo)
_test_contains "unknown command suggests" "Did you mean: deploy?" "$out"
_test_contains "unknown command Try line" "Try: muster --help" "$out"
out=$(_err status --jsn)
_test_contains "unknown flag suggests from --help" "Did you mean: --json?" "$out"
_test_contains "unknown flag Try line" "Try: muster status --help" "$out"
out=$(_err fleet tset)
_test_contains "fleet subcommand typo" "Did you mean: test?" "$out"
_test_contains "fleet Try line" "Try: muster fleet --help" "$out"
for pair in "env sett:set" "flag lst:list" "ci inti:init" "mcp instal:install" "cloud logn:login" "rollout stauts:status" "hooks aprove:approve" "auth lst:list"; do
  args="${pair%%:*}" want="${pair##*:}"
  # shellcheck disable=SC2086
  out=$(_err $args)
  _test_contains "muster ${args} → ${want}" "Did you mean: ${want}?" "$out"
done
for c in deploy restart logs history diff promote abort explain; do
  out=$(_err "$c" apii)
  _test_contains "muster ${c} apii → api" "Did you mean: api?" "$out"
done
out=$(_err env set --sceret X=1)
_test_contains "env flag typo" "Did you mean: --secret?" "$out"
out=$(_err logs)
_test_contains "logs without a service or TTY names the services" "api worker" "$out"
_test_not_contains "errors don't leak bash noise" "line " "$(_err deploy --dryrun; _err fleet tset)"

# Fleet servers
cat > remotes.json <<'JSON'
{"machines":{"prod-1":{"host":"10.0.0.1","user":"d","mode":"muster"},"prod-2":{"host":"10.0.0.2","user":"d","mode":"muster"}},
 "groups":{"prod":["prod-1","prod-2"]},"deploy_order":["prod"]}
JSON
out=$(_err fleet logs prd-1 api)
_test_contains "fleet server typo" "Did you mean: prod-1?" "$out"
out=$(_err fleet deploy prdo)
_test_contains "fleet target typo (server or group)" "Did you mean: prod?" "$out"

# ────────────────────────────────────────
echo ""
echo "  muster completion"
# ────────────────────────────────────────
out=$("$M" completion --help 2>&1)
_test_contains "completion --help shows install lines" "~/.config/fish/completions/muster.fish" "$out"
for sh in bash zsh fish; do
  out=$("$M" completion "$sh" 2>&1); rc=$?
  _test_eq "completion ${sh} exits 0" "0" "$rc"
  _test_contains "completion ${sh} calls --list" "completion --list" "$out"
done
_test "bash script parses" bash -n <("$M" completion bash)
if command -v zsh >/dev/null 2>&1; then
  _test "zsh script parses" zsh -n <("$M" completion zsh)
fi
if command -v fish >/dev/null 2>&1; then
  _test "fish script parses" fish -n <("$M" completion fish)
fi
_test_contains "--list commands has rollout" " rollout " " $("$M" completion --list commands) "
_test_contains "--list commands has completion" " completion " " $("$M" completion --list commands) "
_test_eq "--list services reads muster.json" "api worker" "$("$M" completion --list services | sed 's/ *$//')"
_test_contains "--list servers reads the fleet" "prod-1" "$("$M" completion --list servers)"
_test_contains "--list flags deploy" "--dry-run" "$("$M" completion --list flags deploy)"
_test_contains "--list subcommands fleet" "logs" "$("$M" completion --list subcommands fleet)"
_test_eq "--list argkind mcp install" "claude claude-desktop cursor vscode" "$("$M" completion --list argkind mcp install)"

# Drive the bash completion function itself (bash 3.2 compatible)
_comp() {
  PATH="$MUSTER_ROOT/bin:$PATH" bash -c '
    eval "$(muster completion bash)"
    COMP_WORDS=("$@"); COMP_CWORD=$(( ${#COMP_WORDS[@]} - 1 ))
    _muster; printf "%s " "${COMPREPLY[@]}"' _ "$@"
}
_test_contains "bash: muster dep<TAB>" "deploy" "$(_comp muster dep)"
_test_eq "bash: muster deploy <TAB> → services" "api worker" "$(_comp muster deploy "" | sed 's/ *$//')"
_test_contains "bash: muster deploy --dr<TAB>" "--dry-run" "$(_comp muster deploy --dr)"
_test_contains "bash: muster fleet logs <TAB> → servers" "prod-2" "$(_comp muster fleet logs "")"
_test_contains "bash: muster ask --server <TAB>" "prod-1" "$(_comp muster ask --server "")"
_test_eq "bash: --strategy <TAB>" "rolling blue-green canary" "$(_comp muster deploy api --strategy "" | sed 's/ *$//')"
# Every command with subcommands in completion actually routes them
for c in fleet env flag ci mcp cloud rollout auth group trust; do
  subs=$("$M" completion --list subcommands "$c")
  _test "completion knows ${c} subcommands" test -n "$subs"
done


# Environment variables are documented where users look
_test_contains "restart --help documents MUSTER_HEALTH_WAIT" "MUSTER_HEALTH_WAIT" "$("$M" restart --help)"
_test_contains "rollback --help documents MUSTER_HEALTH_WAIT" "MUSTER_HEALTH_WAIT" "$("$M" rollback --help)"
_test_contains "deploy --help documents MUSTER_DEPLOY_USER" "MUSTER_DEPLOY_USER" "$("$M" deploy --help)"
_test_contains "cloud --help documents MUSTER_CLOUD_NO_KEYCHAIN" "MUSTER_CLOUD_NO_KEYCHAIN" "$("$M" cloud --help)"
_test_contains "ask --help documents MUSTER_AI_NO_KEYCHAIN" "MUSTER_AI_NO_KEYCHAIN" "$("$M" ask --help)"
_test_contains "env --help documents MUSTER_ENV_KEY_DIR" "MUSTER_ENV_KEY_DIR" "$("$M" env --help)"

# Help matches the code
_fh=$("$M" fleet --help 2>&1 || true)
_test_not_contains "fleet --help: init no longer claims remotes.json" "remotes.json" "$_fh"
_test_contains "fleet --help lists --rolling/--sequential" "--rolling" "$_fh"
_dh=$("$M" doctor --help)
_dn=$(printf '%s\n' "$_dh" | sed -n '/^Categories:/,/^$/p' | grep -c '^  [A-Z]')
_test_contains "doctor --help: category count matches the list" "across $(( _dn - 1 )) categories" "$_dh"
_test_contains "auth --help: logs is a read-scope command" "read     View status, history, logs" "$("$M" auth --help)"
_test_contains "setup --help documents --cmd" "--cmd <spec>" "$("$M" setup --help)"
_test_contains "setup --help documents --deploy-cmd" "--deploy-cmd <spec>" "$("$M" setup --help)"

_test_summary
