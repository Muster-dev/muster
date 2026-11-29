#!/usr/bin/env bash
# tests/test_runner.sh — Discover and run all test files
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Isolate every test from the real home directory: tests must never read
# or write ~/.muster (skills, tokens, settings) on the developer's machine.
_TEST_HOME=$(mktemp -d)
trap 'rm -rf "$_TEST_HOME"' EXIT
export HOME="$_TEST_HOME"
export MUSTER_CLOUD_NO_KEYCHAIN=1 MUSTER_NO_BROWSER=1
# Tests deploy failing services on purpose: no ::error annotations on the
# repo's own CI runs (tests/test_ci.sh turns them on where it checks them).
export MUSTER_GITHUB_ANNOTATIONS=off

failures=0
ran=0
# MUSTER_TEST_SHARD=i/n runs every n-th file starting at i (0-based), so CI
# can split the suite across parallel jobs (the macOS runners are slow).
shard_i=0 shard_n=1
if [[ "${MUSTER_TEST_SHARD:-}" =~ ^([0-9]+)/([1-9][0-9]*)$ ]]; then
  shard_i=${BASH_REMATCH[1]} shard_n=${BASH_REMATCH[2]}
fi
idx=0

for f in "$SCRIPT_DIR"/test_*.sh "$SCRIPT_DIR"/test-*.sh; do
  [[ -f "$f" ]] || continue
  name=$(basename "$f")
  # Skip helpers and this runner
  [[ "$name" == "test_helpers.sh" ]] && continue
  [[ "$name" == "test_runner.sh" ]] && continue
  idx=$(( idx + 1 ))
  (( (idx - 1) % shard_n == shard_i )) || continue

  echo ""
  echo "=== ${name} ==="
  ran=$(( ran + 1 ))
  if ! bash "$f"; then
    failures=$(( failures + 1 ))
  fi
done

echo ""
echo "────────────────────────────────"
if (( failures == 0 )); then
  printf '\033[38;5;114mAll %d test files passed\033[0m\n' "$ran"
else
  printf '\033[38;5;203m%d/%d test files had failures\033[0m\n' "$failures" "$ran"
fi
echo ""

exit $failures
