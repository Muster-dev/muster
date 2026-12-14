#!/usr/bin/env bash
# Exercise the real entry point. Every project, setting and command is local.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
M="$MUSTER_ROOT/bin/muster"
source "$SCRIPT_DIR/test_helpers.sh"

BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$BASE"' EXIT
export HOME="$BASE/home" TMPDIR="$BASE/temp with spaces" NO_COLOR=1
export MUSTER_NO_VERIFY=true MUSTER_NO_BROWSER=1 MUSTER_CLOUD_NO_KEYCHAIN=1
mkdir -p "$HOME" "$TMPDIR" "$BASE/bin" "$BASE/empty" "$BASE/project/.muster/hooks/web"
cd "$BASE/empty" || exit 1
export PATH="$BASE/bin:$PATH"
# Catch network / infrastructure calls with or without the caller's env.
for name in docker kubectl curl ssh muster-tunnel muster-tui; do
  printf '#!/bin/sh\necho %s >> "%s"\nexit 1\n' "$name" "$BASE/external" > "$BASE/bin/$name"
  chmod +x "$BASE/bin/$name"
done

echo "  Getting started"
out=$("$M" </dev/null); rc=$?
_test_eq "piped no-arg help exits successfully" 0 "$rc"
_test_contains "shows a safe starting command" "muster demo" "$out"
_test_contains "shows the preview" "muster setup --scan --dry-run" "$out"
_test_not_contains "no terminal escape in piped output" $'\033' "$out"
_test "no-arg output does not provision a TUI token" test ! -e "$HOME/.muster"
out=$("$M" --minimal </dev/null)
_test_contains "minimal mode keeps the no-project message" "no project found here" "$out"
_test "minimal mode skips welcome" test ! -f "$HOME/.muster/.first_run_done"
_test_contains "contribute points to the real scanner test" "bash tests/test_scanner.sh" "$("$M" contribute)"
_test_contains "help includes the failure example" "--failure" "$("$M" help demo)"
_test_contains "completion includes demo" " demo " " $("$M" completion --list commands) "
out=$("$M" demo --broken 2>&1); rc=$?
_test_eq "demo rejects unknown flags" 1 "$rc"
_test_contains "demo flag hint" "muster demo --help" "$out"

echo "  Isolated deploy"
cd "$BASE/project" || exit 1
cat > muster.json <<'JSON'
{"project":"real-project","services":{"web":{"name":"web"}},"deploy_order":["web"]}
JSON
printf '#!/bin/sh\ntouch "%s"\n' "$BASE/real-hook-ran" > .muster/hooks/web/deploy.sh
chmod +x .muster/hooks/web/deploy.sh
before=$(cksum muster.json .muster/hooks/web/deploy.sh)
out=$(MUSTER_CLOUD_TOKEN=unused MUSTER_APPROVE_HOOKS=1 "$M" demo </dev/null 2>&1); rc=$?
_test_eq "sample succeeds" 0 "$rc"
_test_contains "sample identifies its project" "bookshop" "$out"
_test_contains "all three local checks ran" "3" "$(printf '%s\n' "$out" | grep -c ' healthy$')"
_test_not_contains "no real project in output" "real-project" "$out"
_test_not_contains "no ANSI in sample" $'\033' "$out"
out=$("$M" demo --failure </dev/null 2>&1); rc=$?
_test_eq "expected failure is a successful demonstration" 0 "$rc"
_test_contains "identifies the planned failure" "failed as planned" "$out"
_test_contains "runs the offline explanation" "Likely cause:" "$out"
_test_contains "diagnoses the sample lockfile" "lockfile" "$out"
_test "original hooks never ran" test ! -f "$BASE/real-hook-ran"
_test_eq "project files unchanged" "$before" "$(cksum muster.json .muster/hooks/web/deploy.sh)"
_test "no deploy log in the real project" test ! -e .muster/logs
_test "no global state, trust or registration" test ! -e "$HOME/.muster"
_test_eq "temporary samples cleaned up" "" "$(find "$TMPDIR" -name 'muster-demo.*' -print)"

if command -v python3 >/dev/null 2>&1; then
  echo "  Interactive first run"
  out=$(python3 "$SCRIPT_DIR/pty_drive.py" "$BASE/empty" 12 "[Q]uit=>q" -- "$M" 2>&1); rc=$?
  _test_eq "quit without launching setup" 0 "$rc"
  _test_contains "first run offers an isolated sample" "muster demo" "$out"
  _test_file_exists "first-run sentinel created" "$HOME/.muster/.first_run_done"
  mkdir -p "$BASE/preview-home"
  echo 'FROM scratch' > "$BASE/empty/Dockerfile"
  out=$(HOME="$BASE/preview-home" python3 "$SCRIPT_DIR/pty_drive.py" "$BASE/empty" 20 "[Q]uit=>p" -- "$M" 2>&1); rc=$?
  _test_eq "first-run preview exits successfully" 0 "$rc"
  _test_contains "preview displays results" "Setup preview" "$out"
  _test "preview doesn't write project files" test ! -e "$BASE/empty/muster.json"
  _test "preview doesn't create hooks" test ! -e "$BASE/empty/.muster"
else
  echo "  (python3 unavailable, skipping PTY checks)"
fi
_test "no infrastructure tools or TUI launched" test ! -e "$BASE/external"
_test_summary
