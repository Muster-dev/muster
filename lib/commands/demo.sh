#!/usr/bin/env bash
# A real, local deploy with file-backed services. Nothing from the caller's
# project (config, hooks, git environment, cloud credentials) is needed.

_demo_run() {
  env -i PATH="$PATH" HOME="$sample/home" TMPDIR="$sample/tmp" \
    GIT_CEILING_DIRECTORIES="$sample" MUSTER_CLOUD_ACTIVITY=off \
    MUSTER_CLOUD_NO_KEYCHAIN=1 MUSTER_NO_BROWSER=1 NO_COLOR=1 \
    "$MUSTER_ROOT/bin/muster" --minimal "$@" </dev/null
}

# Use a subshell: never replace traps or change the dashboard's directory.
cmd_demo() (
  local failure=false
  case "${1:-}" in
    -h|--help)
      cat <<'HELP'
Usage: muster demo [--failure]

Run a sample deployment in a temporary folder. The hooks write files and
check them locally. No server, cloud account or running containers needed.

  --failure    Make the web hook fail and explain the sample log offline
  -h, --help   Show this help

Run from any folder. The sample and its history are removed on exit.
HELP
      return 0 ;;
    --failure) failure=true; shift ;;
  esac
  if (( $# > 0 )); then _unknown_flag "$1" demo; return 1; fi
  _need_cmd jq "the demo checks each service in the deploy history" || return 1
  umask 077
  local base sample svc dir previous="" rc=0
  base=$(cd -- "${TMPDIR:-/tmp}" && pwd -P) || return 1
  sample=$(mktemp -d "$base/muster-demo.XXXXXXXX") || return 1
  trap 'rm -rf -- "${sample:?}"' EXIT
  trap 'exit 130' INT TERM HUP
  mkdir -p "$sample/home" "$sample/tmp" "$sample/bookshop" || return 1
  cd -- "$sample/bookshop" || return 1

  cat > muster.json <<'JSON' || return 1
{
  "project": "bookshop",
  "deploy_order": ["redis", "api", "web"],
  "services": {
    "redis": {"name":"redis", "health":{"enabled":true,"type":"command"}},
    "api":   {"name":"api",   "health":{"enabled":true,"type":"command"}},
    "web":   {"name":"web",   "health":{"enabled":true,"type":"command"}}
  }
}
JSON
  for svc in redis api web; do
    dir=".muster/hooks/$svc"
    mkdir -p "$dir" || return 1
    {
      printf '#!/usr/bin/env bash\nset -e\n'
      if [[ -n "$previous" ]]; then
        printf 'test -s .muster/%s.ready\n' "$previous"
      fi
      if [[ "$failure" == true && "$svc" == web ]]; then
        printf 'echo "npm ci: package-lock.json is out of sync" >&2\nexit 1\n'
      else
        printf 'echo ready > .muster/%s.ready\necho "%s deployed"\n' "$svc" "$svc"
      fi
    } > "$dir/deploy.sh" || return 1
    printf '#!/usr/bin/env bash\ntest -s .muster/%s.ready\n' "$svc" > "$dir/health.sh" || return 1
    chmod 700 "$dir/deploy.sh" "$dir/health.sh" || return 1
    previous=$svc
  done

  if [[ "$MUSTER_QUIET" != true ]]; then
    printf '\n  %b%bmuster demo%b   bookshop   %blocal sample%b\n\n' "$BOLD" "$ACCENT_BRIGHT" "$RESET" "$DIM" "$RESET"
    printf '  The hooks write temporary files and check them in order.\n'
    printf '  redis %s api %s web\n\n' "$SYM_ARROW" "$SYM_ARROW"
    [[ "$failure" == true ]] && printf '  The web hook will fail on purpose.\n'
    printf '  %b$%b muster deploy\n' "$ACCENT" "$RESET"
  fi
  # --yes applies only inside this new, private project and private HOME.
  _demo_run deploy --yes --stop-on-failure > "$sample/output" 2>&1 || rc=$?
  local events=.muster/logs/deploy-events.log
  if [[ ! -s "$events" ]] || ! jq -es --argjson fail "$failure" '
      map(select(.action == "deploy")) |
      map(.service) == ["redis","api","web"] and
      (.[0:2] | all(.status == "ok" and .health == "healthy")) and
      (if $fail then .[2].status == "failed"
       else .[2].status == "ok" and .[2].health == "healthy" end)
    ' "$events" >/dev/null || [[ "$failure" == false && $rc != 0 ]] || [[ "$failure" == true && $rc != 1 ]]; then
    err "The sample did not finish as expected."
    tail -n 14 "$sample/output" >&2
    return 1
  fi
  [[ "$MUSTER_QUIET" == true ]] && return 0
  for svc in redis api web; do
    if [[ "$failure" == true && "$svc" == web ]]; then
      printf '    %b%s%b web       failed as planned\n\n' "$RED" "$SYM_ERR" "$RESET"
      printf '  %b$%b muster explain web\n' "$ACCENT" "$RESET"
      _demo_run explain web || return 1
    else
      printf '    %b%s%b %-9s %bhealthy%b\n' "$GREEN" "$SYM_OK" "$RESET" "$svc" "$GREEN" "$RESET"
    fi
  done
  printf '\n  %bSample complete. Its files are removed on exit.%b\n' "$DIM" "$RESET"
  next_hints "muster setup --scan --dry-run" "Preview your own project" \
    "muster setup" "Configure it when ready"
  echo ""
)
