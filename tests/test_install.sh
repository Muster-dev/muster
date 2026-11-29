#!/usr/bin/env bash
# tests/test_install.sh — installer helpers: PATH profile, checksums
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test_helpers.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Run a snippet with the installer's helpers loaded (nothing is installed)
_inst() {
  (export MUSTER_INSTALL_SOURCE_ONLY=1 MUSTER_YES=1
   # shellcheck disable=SC1091
   source "$MUSTER_ROOT/install.sh" >/dev/null 2>&1
   eval "$1")
}

echo "  Installer — PATH profile"
H="$TMP/h1"; mkdir -p "$H"
_test_eq "zsh → ~/.zshrc" "$H/.zshrc" "$(HOME="$H" SHELL=/bin/zsh _inst _path_profile)"
_test_eq "unknown shell, nothing there → ~/.profile" "$H/.profile" "$(HOME="$H" SHELL=/bin/sh _inst _path_profile)"
touch "$H/.bashrc"
_test_eq "unknown shell → an existing ~/.bashrc" "$H/.bashrc" "$(HOME="$H" SHELL= _inst _path_profile)"
if [[ "$(uname -s)" != "Darwin" ]]; then
  _test_eq "bash → ~/.bashrc" "$H/.bashrc" "$(HOME="$H" SHELL=/bin/bash _inst _path_profile)"
fi
_test_eq "export line keeps \$HOME literal" 'export PATH="$HOME/.local/bin:$PATH"' \
  "$(HOME="$H" MUSTER_BIN_DIR="$H/.local/bin" _inst _path_export_line)"
HOME="$H" MUSTER_BIN_DIR="$H/.local/bin" _inst '_path_add "$HOME/.profile"; _path_add "$HOME/.profile"'
_test_eq "PATH line added once" "1" "$(grep -c 'local/bin' "$H/.profile")"

echo "  Installer — PATH step (non-interactive)"
# Run only the PATH step: the installer from "Step 2: PATH" to "Step 3"
_step_src="$TMP/path_step.sh"
{
  echo 'set -euo pipefail'
  sed -n '/^_sha256() {/,/^\[\[ -n "\${MUSTER_INSTALL_SOURCE_ONLY:-}" \]\] && return 0/p' "$MUSTER_ROOT/install.sh" | sed '$d'
  echo '_step() { printf "[%s] %s\n" "$1" "$2"; }'
  echo '_D="" _R="" _G="" _W="" _Y="" _RD=""'
  sed -n '/^# Step 2: PATH/,/^# Step 3: Optional components/p' "$MUSTER_ROOT/install.sh"
} > "$_step_src"
H2="$TMP/h2"; mkdir -p "$H2"
out=$(HOME="$H2" SHELL=/bin/zsh BIN_DIR="$H2/.local/bin" _interactive=false PATH="/usr/bin:/bin" bash "$_step_src" 2>&1)
_test "non-interactive: profile untouched" test ! -f "$H2/.zshrc"
_test_contains "non-interactive: prints the line" 'export PATH="$HOME/.local/bin:$PATH"' "$out"
_test_contains "non-interactive: mentions MUSTER_MODIFY_PATH=1" "MUSTER_MODIFY_PATH=1" "$out"
out=$(HOME="$H2" SHELL=/bin/zsh BIN_DIR="$H2/.local/bin" _interactive=false MUSTER_MODIFY_PATH=1 PATH="/usr/bin:/bin" bash "$_step_src" 2>&1)
_test_contains "MUSTER_MODIFY_PATH=1 adds it" "Added to $H2/.zshrc" "$out"
_test_contains "line written to ~/.zshrc" 'export PATH="$HOME/.local/bin:$PATH"' "$(cat "$H2/.zshrc")"
out=$(HOME="$H2" SHELL=/bin/zsh BIN_DIR="$H2/.local/bin" _interactive=false PATH="$H2/.local/bin:/usr/bin:/bin" bash "$_step_src" 2>&1)
_test_not_contains "already on PATH: step skipped" "Configuring PATH" "$out"

echo "  Installer — checksums"
printf 'hello\n' > "$TMP/muster-tui-linux-amd64"
_sum=$(_inst "_sha256 '$TMP/muster-tui-linux-amd64'")
_test_eq "sha256 of a file" "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03" "$_sum"
printf '%s  muster-tui-darwin-arm64\n%s *muster-tui-linux-amd64\n' "deadbeef" "$_sum" > "$TMP/checksums.txt"
_test_eq "checksum lookup (binary-mode * prefix)" "$_sum" "$(_inst "_checksum_for '$TMP/checksums.txt' muster-tui-linux-amd64")"
_test_eq "checksum lookup: missing name → empty" "" "$(_inst "_checksum_for '$TMP/checksums.txt' muster-tui-linux-arm64")"
_test_eq "checksum lookup: no checksums.txt → empty" "" "$(_inst "_checksum_for '$TMP/nope.txt' muster-tui-linux-amd64")"
_test "installer verifies muster-tui against checksums.txt" grep -q 'checksums.txt' <(sed -n '/Installing muster-tui/,/muster-tui binary/p' "$MUSTER_ROOT/install.sh")

_test_summary
