#!/usr/bin/env bash
# Run the documented example as a contributor would, in an isolated copy.
set -eo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/test_helpers.sh"

workspace=$(mktemp -d)
trap 'rm -rf "$workspace"' EXIT
export HOME="$workspace/home" MUSTER_CLOUD_NO_KEYCHAIN=1 MUSTER_NO_BROWSER=1 NO_COLOR=1
mkdir -p "$HOME" "$workspace/site/.muster/hooks/web"
cd "$workspace/site"
# Only use the tracked inputs, even after a contributor has tried the example.
sample="$ROOT/examples/local-deploy"
cp "$sample/muster.json" "$sample/release.txt" .
for hook in deploy health rollback logs; do
  cp "$sample/.muster/hooks/web/$hook.sh" ".muster/hooks/web/$hook.sh"
done
cli="$ROOT/bin/muster"
preview=$("$cli" deploy web --dry-run </dev/null)
_test_contains "preview names web" "Deploying web" "$preview"
_test "preview leaves the first release unpublished" test ! -e releases/current
"$cli" hooks approve --yes </dev/null >/dev/null
printf 'release one\n' >release.txt
"$cli" deploy web </dev/null >/dev/null
_test_eq "first deploy" "release one" "$(cat releases/current)"
_test_contains "status checks the local artifact" "1 healthy" "$("$cli" status)"
printf 'release two\n' >release.txt
"$cli" deploy web </dev/null >/dev/null
_test_eq "second deploy" "release two" "$(cat releases/current)"
_test_eq "previous release retained" "release one" "$(cat releases/previous)"
"$cli" rollback web </dev/null >/dev/null
_test_eq "rollback restores the first message" "release one" "$(cat releases/current)"
_test_contains "log hook records rollback" "Restored release one" "$("$cli" logs web --tail 1)"
: >release.txt
rc=0
"$cli" deploy web </dev/null >/dev/null 2>&1 || rc=$?
_test_eq "rejects an empty release" "1" "$rc"
_test_eq "failed build leaves the current release intact" "release one" "$(cat releases/current)"
_test_summary
