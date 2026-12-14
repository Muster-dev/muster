#!/usr/bin/env bash
# tests/test_tui.sh — Tests for TUI components (matrix, dashboard helpers, color mode)
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/test_helpers.sh"

# Disable colors for test isolation
GREEN="" YELLOW="" RED="" RESET="" BOLD="" DIM="" ACCENT="" ACCENT_BRIGHT="" WHITE="" GRAY=""
MUSTER_QUIET="true"
MUSTER_VERBOSE="false"
TERM_COLS=80
TERM_ROWS=24

source "$MUSTER_ROOT/lib/core/logger.sh"
source "$MUSTER_ROOT/lib/core/utils.sh"

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

# ────────────────────────────────────────
echo "  TUI — Matrix animation"
# ────────────────────────────────────────

source "$MUSTER_ROOT/lib/tui/matrix.sh"

# _matrix_splash function should exist
_test "_matrix_splash function exists" type -t _matrix_splash

# MUSTER_MINIMAL=true should skip animation entirely (fast, no output)
MUSTER_MINIMAL="true"
_output=$(_matrix_splash 2>&1)
_test_eq "matrix skipped in minimal mode (no output)" "" "$_output"
MUSTER_MINIMAL="false"

# ────────────────────────────────────────
echo ""
echo "  TUI — Dashboard bar helper"
# ────────────────────────────────────────

source "$MUSTER_ROOT/lib/tui/menu.sh" 2>/dev/null || true
source "$MUSTER_ROOT/lib/tui/spinner.sh" 2>/dev/null || true
source "$MUSTER_ROOT/lib/core/build_context.sh" 2>/dev/null || true
source "$MUSTER_ROOT/lib/core/updater.sh" 2>/dev/null || true
source "$MUSTER_ROOT/lib/core/just_runner.sh" 2>/dev/null || true
source "$MUSTER_ROOT/lib/tui/dashboard.sh" 2>/dev/null || true

# _dashboard_bar should render left and right text
_output=$(_dashboard_bar "muster" "v1.0.0  " 2>&1)
_test_contains "dashboard bar contains left text" "muster" "$_output"
_test_contains "dashboard bar contains right text" "v1.0.0" "$_output"

# ────────────────────────────────────────
echo ""
echo "  TUI — Dashboard separator"
# ────────────────────────────────────────

_output=$(_dashboard_rule 2>&1)
_test_contains "dashboard rule contains separator chars" "─" "$_output"

# ────────────────────────────────────────
echo ""
echo "  TUI — Dashboard service line"
# ────────────────────────────────────────

_output=$(_dashboard_print_svc_line "●" "" "api" "healthy" "" 50 2>&1)
_test_contains "service line shows service name" "api" "$_output"
_test_contains "service line shows status label" "healthy" "$_output"

# With credential warning
_output=$(_dashboard_print_svc_line "●" "" "api" "healthy" "KEY" 50 2>&1)
_test_contains "service line shows cred warning" "KEY" "$_output"

# ────────────────────────────────────────
echo ""
echo "  TUI — Color mode never produces no ANSI"
# ────────────────────────────────────────

# When all color vars are empty (simulating color_mode=never),
# dashboard_bar should produce no ANSI escape sequences
GREEN="" YELLOW="" RED="" RESET="" BOLD="" DIM="" ACCENT="" ACCENT_BRIGHT="" WHITE="" GRAY=""
_output=$(_dashboard_print_svc_line "o" "" "redis" "disabled" "" 50 2>&1)
# Check no ESC byte in output (ANSI escapes start with \033)
_has_ansi="false"
case "$_output" in
  *$'\033'*) _has_ansi="true" ;;
esac
_test_eq "no ANSI escapes with empty color vars" "false" "$_has_ansi"

# ────────────────────────────────────────
echo ""
echo "  TUI — q quits, shell deploys return to the shell (issue #25)"
# ────────────────────────────────────────

if command -v python3 >/dev/null 2>&1; then
  cat > "$TMPDIR/menu_q.sh" <<EOF
source "$MUSTER_ROOT/lib/core/colors.sh"; source "$MUSTER_ROOT/lib/core/logger.sh"
source "$MUSTER_ROOT/lib/core/utils.sh"; source "$MUSTER_ROOT/lib/tui/menu.sh"
MUSTER_MINIMAL=false
menu_select "Pick" "one" "two"
echo "result=\$MENU_RESULT key=\$MENU_KEY"
EOF
  _out=$(python3 "$SCRIPT_DIR/pty_drive.py" "$TMPDIR" 10 "two=>q" -- bash "$TMPDIR/menu_q.sh" 2>&1) || true
  _test_contains "q leaves the menu with MENU_KEY=q" "result=__back__ key=q" "$_out"
  _out=$(python3 "$SCRIPT_DIR/pty_drive.py" "$TMPDIR" 10 "two=>\\e" -- bash "$TMPDIR/menu_q.sh" 2>&1) || true
  _test_contains "Esc leaves the menu without MENU_KEY" "result=__back__ key=" "$_out"
  _test_not_contains "Esc is not q" "key=q" "$_out"

  _P="$TMPDIR/proj25"
  mkdir -p "$_P" "$TMPDIR/home25/.muster"
  printf '{"tui_mode":"bash","update_check":"off"}\n' > "$TMPDIR/home25/.muster/settings.json"
  (cd "$_P" && HOME="$TMPDIR/home25" MUSTER_NO_VERIFY=true "$MUSTER_ROOT/bin/muster" setup --services web --stack bare --health web=none --name p25 --force >/dev/null 2>&1) || true
  printf '#!/usr/bin/env bash\necho "web deployed"\n' > "$_P/.muster/hooks/web/deploy.sh"
  _rc=0
  _out=$(HOME="$TMPDIR/home25" MUSTER_NO_VERIFY=true python3 "$SCRIPT_DIR/pty_drive.py" "$_P" 30 \
    "any key to continue=>x" -- "$MUSTER_ROOT/bin/muster" deploy --yes 2>&1) || _rc=$?
  _test_contains "shell deploy ran" "web deployed" "$_out"
  _test_eq "shell deploy exits by itself (no dashboard)" "0" "$_rc"
  _test_not_contains "no Press any key after a shell deploy" "Press any key" "$_out"

  _rc=0
  _out=$(HOME="$TMPDIR/home25" MUSTER_NO_VERIFY=true python3 "$SCRIPT_DIR/pty_drive.py" "$_P" 30 \
    "Quit=>q" -- "$MUSTER_ROOT/bin/muster" 2>&1) || _rc=$?
  _test_contains "bash dashboard shows its menu" "Actions" "$_out"
  _test_eq "q quits the bash dashboard" "0" "$_rc"
else
  echo "  (python3 not available — skipping TTY tests)"
fi


echo "  TUI — site preview, health and narrow widths"
(
  export HOME="$TMPDIR/view-home" MUSTER_ROOT MUSTER_MINIMAL=true
  mkdir -p "$HOME" "$TMPDIR/left/.muster/hooks/api" "$TMPDIR/right"
  source "$MUSTER_ROOT/lib/core/config.sh"
  source "$MUSTER_ROOT/lib/tui/dashboard.sh"
  a=$(_dashboard_cache_dir "$TMPDIR/left")
  b=$(_dashboard_cache_dir "$TMPDIR/right")
  [[ "$a" != "$b" ]] && echo scoped
  cd "$TMPDIR/left"
  CONFIG_FILE="$PWD/muster.json"
  cat >"$CONFIG_FILE" <<'JSON'
{"project":"bookshop","services":{"api":{"name":"api","deploy_timeout":43,"health":{"type":"command"}}},"deploy_order":["api"]}
JSON
  printf '#!/bin/bash\n[[ "$MUSTER_PROJECT_DIR" == "$PWD" && "$MUSTER_DEPLOY_TIMEOUT" == 43 ]]\n' > .muster/hooks/api/health.sh
  chmod +x .muster/hooks/api/health.sh
  _hook_manifest_generate "$PWD" > /dev/null
  _dashboard_health_state api "$PWD" 2
  echo 'touch should-not-run' >> .muster/hooks/api/health.sh
  _dashboard_health_state api "$PWD" 2
  test ! -e should-not-run
) >"$TMPDIR/dashboard-states"
_test_eq "scoped cache + hook runner + changed hook" $'scoped\nhealthy\nblocked' "$(cat "$TMPDIR/dashboard-states")"
_row=$(_dashboard_print_svc_line "*" "" "a-very-long-service-name-that-cannot-fit" "healthy" "" 30)
_test "service line fits a narrow screen" test "${#_row}" -le 30
_test_contains "health survives truncation" "healthy" "$_row"
_test_contains "status -h shows help" "Usage: muster status" "$(HOME="$TMPDIR/help-home" "$MUSTER_ROOT/bin/muster" status -h)"
_test_contains "doctor -h shows help" "Usage: muster doctor" "$(HOME="$TMPDIR/help-home" "$MUSTER_ROOT/bin/muster" doctor -h)"

_test_summary
