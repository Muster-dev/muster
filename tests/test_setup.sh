#!/usr/bin/env bash
# tests/test_setup.sh — Tests for muster setup / muster init
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/test_helpers.sh"
source "$SCRIPT_DIR/mock_helpers.sh"

TMPDIR=$(mktemp -d)
export HOME="${TMPDIR}/home"
mkdir -p "$HOME"
# docker is a fake that's installed and running: whether the machine has
# docker must not change what setup asks (a missing docker adds an install
# prompt in a TTY).
_mock_init
trap 'rm -rf "$TMPDIR"; _mock_cleanup' EXIT

# ────────────────────────────────────────
echo "  Setup --scan — 3-service Docker Compose project"
# ────────────────────────────────────────

PROJ="${TMPDIR}/sample-app"
mkdir -p "${PROJ}/api" "${PROJ}/web"
cat > "${PROJ}/docker-compose.yml" << 'EOF'
services:
  api: { build: ./api, ports: ["8080:8080"] }
  web: { build: ./web, ports: ["3000:3000"] }
  redis: { image: "redis:7", ports: ["6379:6379"] }
EOF
printf 'FROM node:20\nEXPOSE 8080\n' > "${PROJ}/api/Dockerfile"
printf 'FROM node:20\nEXPOSE 3000\n' > "${PROJ}/web/Dockerfile"
printf '{"name":"web","dependencies":{"express":"^4.18.0"}}\n' > "${PROJ}/web/package.json"

_out=$(cd "$PROJ" && "$MUSTER_ROOT/bin/muster" --no-verify setup --scan 2>&1)

_test_file_exists "creates muster.json" "${PROJ}/muster.json"
_test_not_contains "no jq error in output" "jq: error" "$_out"
_test_not_contains "no empty filename error in output" "Could not open file" "$_out"
_test_not_contains "no ANSI escape codes when stdout is not a TTY" $'\033[' "$_out"

# Check actionable completion summary
_test_contains "summary lists redis tcp :6379" "tcp :6379" "$_out"
_test_contains "summary lists api tcp :8080" "tcp :8080" "$_out"
_test_contains "summary lists web tcp :3000" "tcp :3000" "$_out"
_test_contains "summary prints muster deploy --dry-run" "muster deploy --dry-run" "$_out"
_test_contains "summary prints muster deploy" "muster deploy" "$_out"
_test_contains "summary prints dashboard command" "Open the dashboard" "$_out"

# Verify generated muster.json structure
_has_root=$(jq 'has("root")' "${PROJ}/muster.json")
_test_eq "generated muster.json has no root key" "false" "$_has_root"

# Service names default to keys (not friendly names like "API Server")
_test_eq "api name defaults to key" "api" "$(jq -r '.services.api.name' "${PROJ}/muster.json")"
_test_eq "web name defaults to key" "web" "$(jq -r '.services.web.name' "${PROJ}/muster.json")"
_test_eq "redis name defaults to key" "redis" "$(jq -r '.services.redis.name' "${PROJ}/muster.json")"

# Inferred TCP health checks (timeout 10, enabled true)
_test_eq "api health type is tcp" "tcp" "$(jq -r '.services.api.health.type' "${PROJ}/muster.json")"
_test_eq "api health port is 8080" "8080" "$(jq -r '.services.api.health.port' "${PROJ}/muster.json")"
_test_eq "api health timeout is 10" "10" "$(jq -r '.services.api.health.timeout' "${PROJ}/muster.json")"
_test_eq "api health enabled is true" "true" "$(jq -r '.services.api.health.enabled' "${PROJ}/muster.json")"

_test_eq "web health type is tcp" "tcp" "$(jq -r '.services.web.health.type' "${PROJ}/muster.json")"
_test_eq "web health port is 3000" "3000" "$(jq -r '.services.web.health.port' "${PROJ}/muster.json")"
_test_eq "web health enabled is true" "true" "$(jq -r '.services.web.health.enabled' "${PROJ}/muster.json")"

_test_eq "redis health type is tcp" "tcp" "$(jq -r '.services.redis.health.type' "${PROJ}/muster.json")"
_test_eq "redis health port is 6379" "6379" "$(jq -r '.services.redis.health.port' "${PROJ}/muster.json")"
_test_eq "redis health enabled is true" "true" "$(jq -r '.services.redis.health.enabled' "${PROJ}/muster.json")"

# Deploy order: infra first
_test_eq "deploy_order puts infra first" "redis,api,web" "$(jq -r '.deploy_order | join(",")' "${PROJ}/muster.json")"

# ────────────────────────────────────────
echo ""
echo "  Setup --scan — infra defaults, HTTP healthcheck, unknown port"
# ────────────────────────────────────────

PROJ2="${TMPDIR}/mixed-app"
mkdir -p "${PROJ2}/worker"
cat > "${PROJ2}/docker-compose.yml" << 'EOF'
services:
  api:
    image: my-api:latest
    ports:
      - "8080:8080"
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8080/health"]
  postgres:
    image: postgres:16
  worker:
    build: ./worker
EOF
printf 'FROM alpine\n' > "${PROJ2}/worker/Dockerfile"

_out2=$(cd "$PROJ2" && "$MUSTER_ROOT/bin/muster" --no-verify setup --scan 2>&1)
_test_not_contains "mixed-app has no jq error" "jq: error" "$_out2"
_test_eq "mixed-app has no root key" "false" "$(jq 'has("root")' "${PROJ2}/muster.json")"
_test_eq "api uses http from compose healthcheck" "http" "$(jq -r '.services.api.health.type' "${PROJ2}/muster.json")"
_test_eq "api health endpoint is /health" "/health" "$(jq -r '.services.api.health.endpoint' "${PROJ2}/muster.json")"
_test_eq "postgres infers default port 5432" "5432" "$(jq -r '.services.postgres.health.port' "${PROJ2}/muster.json")"
_test_eq "postgres health type is tcp" "tcp" "$(jq -r '.services.postgres.health.type' "${PROJ2}/muster.json")"
_test_eq "worker with no port leaves health disabled" "false" "$(jq -r '.services.worker.health.enabled' "${PROJ2}/muster.json")"

# ────────────────────────────────────────
echo ""
echo "  Alias — muster init"
# ────────────────────────────────────────

PROJ3="${TMPDIR}/init-app"
mkdir -p "$PROJ3"
cat > "${PROJ3}/docker-compose.yml" << 'EOF'
services:
  redis:
    image: redis:7
EOF

_init_out=$(cd "$PROJ3" && "$MUSTER_ROOT/bin/muster" --no-verify init --scan 2>&1)
_test_file_exists "muster init --scan creates muster.json" "${PROJ3}/muster.json"
_test_not_contains "muster init --scan has no jq error" "jq: error" "$_init_out"
_test_eq "muster init infers redis port 6379" "6379" "$(jq -r '.services.redis.health.port' "${PROJ3}/muster.json")"

_help_out=$("$MUSTER_ROOT/bin/muster" --no-verify help 2>&1)
_test_contains "muster help documents init alias" "init" "$_help_out"

# ────────────────────────────────────────
echo ""
echo "  Setup — quick-path summary formatting"
# ────────────────────────────────────────

GREEN="" YELLOW="" RED="" RESET="" BOLD="" DIM="" ACCENT="" ACCENT_BRIGHT="" WHITE="" GRAY=""
MUSTER_QUIET="false"
MUSTER_VERBOSE="false"
MUSTER_MINIMAL="true"
export MUSTER_ROOT
source "$MUSTER_ROOT/lib/core/logger.sh"
source "$MUSTER_ROOT/lib/core/utils.sh"
source "$MUSTER_ROOT/lib/core/config.sh"
source "$MUSTER_ROOT/lib/core/registry.sh"
source "$MUSTER_ROOT/lib/commands/setup.sh"

scan_project "$PROJ" 2>/dev/null
_setup_sort_services "${_SCAN_SERVICES[@]}"
_setup_build_summary_lines "$_SCAN_STACK" "${_SETUP_SORTED_SERVICES[@]}"
_summary_str=$(printf '%s\n' "${_SETUP_SUMMARY_LINES[@]}")

_test_contains "summary header shows count and stack" "Found 3 services (Docker Compose)" "$_summary_str"
_test_contains "summary shows redis infra tcp :6379" "redis" "$_summary_str"
_test_contains "summary shows infra tag" "infra" "$_summary_str"
_test_contains "summary shows app tag" "app" "$_summary_str"
_test_contains "summary shows deploy order" "Deploy order: redis → api → web" "$_summary_str"

# ────────────────────────────────────────
echo ""
echo "  Interactive wizard — quick path via PTY"
# ────────────────────────────────────────

if command -v python3 >/dev/null 2>&1; then
  PTY_HOME="${TMPDIR}/pty-home"
  mkdir -p "$PTY_HOME"

  PROJ_INT1="${TMPDIR}/int-proj-1"
  mkdir -p "${PROJ_INT1}/api" "${PROJ_INT1}/web"
  cat > "${PROJ_INT1}/docker-compose.yml" << 'EOF'
services:
  api: { build: ./api, ports: ["8080:8080"] }
  web: { build: ./web, ports: ["3000:3000"] }
  redis: { image: "redis:7", ports: ["6379:6379"] }
EOF
  printf 'FROM node:20\nEXPOSE 8080\n' > "${PROJ_INT1}/api/Dockerfile"
  printf 'FROM node:20\nEXPOSE 3000\n' > "${PROJ_INT1}/web/Dockerfile"
  printf '{"name":"web"}\n' > "${PROJ_INT1}/web/package.json"

  # Print the PTY transcript when a run didn't finish, so CI logs show why.
  _pty_explain() {
    [[ -f "$1" ]] && return 0
    printf '    pty transcript:\n' >&2
    printf '%s\n' "$2" | sed 's/^/    | /' >&2
  }

  # Runs `muster setup` in a PTY, answering each "Choose [" prompt in turn.
  # Args: project-dir answer... (all prompts must be menus)
  _pty_setup() {
    local dir="$1" steps=() a
    shift
    for a in "$@"; do steps[${#steps[@]}]="Choose [=>${a}\n"; done
    python3 "$SCRIPT_DIR/pty_drive.py" "$dir" 60 "${steps[@]}" -- \
      env HOME="$PTY_HOME" MUSTER_MINIMAL=true TERM=dumb \
      "$MUSTER_ROOT/bin/muster" --no-verify setup 2>&1 || true
  }

  # First run (no saved machine_role): 2 prompts — 1 (Just this machine), 1 (Create it)
  _pty_out1=$(_pty_setup "$PROJ_INT1" 1 1)
  _pty_explain "${PROJ_INT1}/muster.json" "$_pty_out1"

  _test_file_exists "interactive quick path creates muster.json" "${PROJ_INT1}/muster.json"
  _test_contains "interactive summary shows Found 3 services" "Found 3 services" "$_pty_out1"
  _test_contains "interactive summary shows Looks good?" "Looks good?" "$_pty_out1"
  _test_contains "interactive completion prints muster deploy --dry-run" "muster deploy --dry-run" "$_pty_out1"
  _test_eq "interactive quick path omits root" "false" "$(jq 'has("root")' "${PROJ_INT1}/muster.json")"
  _test_eq "interactive quick path infers api tcp 8080" "tcp:8080" "$(jq -r '"\(.services.api.health.type):\(.services.api.health.port)"' "${PROJ_INT1}/muster.json")"
  _test_eq "interactive quick path sets creds off" "off" "$(jq -r '.services.api.credentials.mode' "${PROJ_INT1}/muster.json")"
  _test_eq "interactive quick path leaves git_pull off" "false" "$(jq '.services.api | has("git_pull")' "${PROJ_INT1}/muster.json")"
  _test_eq "interactive quick path defaults name to key" "api" "$(jq -r '.services.api.name' "${PROJ_INT1}/muster.json")"

  # Second run (machine_role already saved as local): 1 prompt — 1 (Create it)
  PROJ_INT2="${TMPDIR}/int-proj-2"
  mkdir -p "${PROJ_INT2}/api"
  cat > "${PROJ_INT2}/docker-compose.yml" << 'EOF'
services:
  api: { build: ./api, ports: ["8080:8080"] }
  redis: { image: "redis:7" }
EOF
  _pty_out2=$(_pty_setup "$PROJ_INT2" 1)
  _pty_explain "${PROJ_INT2}/muster.json" "$_pty_out2"

  _test_file_exists "subsequent interactive quick path completes in 1 prompt" "${PROJ_INT2}/muster.json"
  _test_eq "subsequent run infers redis default port 6379" "6379" "$(jq -r '.services.redis.health.port' "${PROJ_INT2}/muster.json")"

  # docker missing with a package manager around: setup offers to install it
  # ([y/N]); declining keeps going to the summary.
  PROJ_INT3="${TMPDIR}/int-proj-3"
  mkdir -p "${PROJ_INT3}/api"
  printf 'services:\n  api: { build: ./api, ports: ["8080:8080"] }\n' > "${PROJ_INT3}/docker-compose.yml"
  _saved_path="$PATH"
  _mock_cmd brew 'exit 0'
  _mock_missing docker
  _pty_out3=$(python3 "$SCRIPT_DIR/pty_drive.py" "$PROJ_INT3" 60 "Run it? [y/N]=>n\n" "Choose [=>1\n" -- \
    env HOME="$PTY_HOME" MUSTER_MINIMAL=true TERM=dumb \
    "$MUSTER_ROOT/bin/muster" --no-verify setup 2>&1 || true)
  export PATH="$_saved_path"
  rm -f "${MOCK_BIN:?}/brew"
  _mock_cmd docker 'exit 0'
  _pty_explain "${PROJ_INT3}/muster.json" "$_pty_out3"
  _test_contains "missing docker offers an install" "isn't installed" "$_pty_out3"
  _test_contains "declined install is skipped" "Skipped." "$_pty_out3"
  _test_file_exists "setup completes after declining the docker install" "${PROJ_INT3}/muster.json"
fi


# ────────────────────────────────────────
echo ""
echo "  Setup --scan — k8s manifests + live cluster: one service per Deployment"
# ────────────────────────────────────────

_mock_kube_cluster
PROJ="${TMPDIR}/k8s-dupes"
mkdir -p "${PROJ}/k8s"
for _s in api web worker; do
  cat > "${PROJ}/k8s/${_s}.yaml" << EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: acme-${_s}
  namespace: acme
spec:
  template:
    spec:
      containers:
        - name: ${_s}
          image: acme/${_s}:1
          ports:
            - containerPort: 8080
EOF
  _kube_seed_deployment "acme-${_s}" acme "acme/${_s}:1" 1
done
# A live readiness probe outranks the manifest's containerPort
_kube_get deployment acme-web acme \
  | jq -c '.spec.template.spec.containers[0].readinessProbe = {httpGet: {path: "/ready", port: 9000}}' \
  | kubectl apply -n acme -f - >/dev/null

_out=$(cd "$PROJ" && "$MUSTER_ROOT/bin/muster" --no-verify setup --scan --namespace acme 2>&1)
_test_eq "3 Deployments give 3 services" "api,web,worker" \
  "$(jq -r '.services | keys | join(",")' "${PROJ}/muster.json")"
_test_eq "services keep their k8s deployment names" "acme-api,acme-web,acme-worker" \
  "$(jq -r '[.services[].k8s.deployment] | join(",")' "${PROJ}/muster.json")"
_test_eq "manifest containerPort replaces the rollout-status fallback" "tcp|8080" \
  "$(jq -r '.services.api.health | "\(.type)|\(.port)"' "${PROJ}/muster.json")"
_test_eq "live probe wins over the manifest" "http|/ready|9000" \
  "$(jq -r '.services.web.health | "\(.type)|\(.endpoint)|\(.port)"' "${PROJ}/muster.json")"

echo ""
echo "  --cmd / --deploy-cmd helpers"

_test "_setup_check_cmd_spec accepts svc=command" _setup_check_cmd_spec --deploy-cmd 'api=./k8s-deploy.sh api' x
_test "_setup_check_cmd_spec accepts = inside the command" _setup_check_cmd_spec --deploy-cmd 'api=make deploy ENV=prod' x
_rc=0; _setup_check_cmd_spec --deploy-cmd 'api=' x >/dev/null 2>&1 || _rc=$?
_test_eq "_setup_check_cmd_spec rejects an empty command" "1" "$_rc"
_rc=0; _setup_check_cmd_spec --deploy-cmd "api=$(printf 'a\rb')" x >/dev/null 2>&1 || _rc=$?
_test_eq "_setup_check_cmd_spec rejects a carriage return" "1" "$_rc"
_rc=0; _setup_check_cmd_spec --cmd "web=$(printf '%*s' 1025 '' | tr ' ' y)" x >/dev/null 2>&1 || _rc=$?
_test_eq "_setup_check_cmd_spec rejects > 1024 chars" "1" "$_rc"
_test_eq "suggestion adds the service with several apps" "./deploy.sh api" "$(_setup_deploy_cmd_suggest ./deploy.sh api 2)"
_test_eq "suggestion is the script alone with one app" "./deploy.sh" "$(_setup_deploy_cmd_suggest ./deploy.sh api 1)"
_test_eq "make targets never get the service" "make deploy" "$(_setup_deploy_cmd_suggest 'make deploy' api 3)"
_FLAG_DEPLOY_CMD=('api-v2=./d.sh')
_test_eq "_setup_deploy_cmd_for matches the name" "./d.sh" "$(_setup_deploy_cmd_for api-v2 api_v2)"
_test_eq "_setup_deploy_cmd_for is empty for others" "" "$(_setup_deploy_cmd_for web web)"
_FLAG_DEPLOY_CMD=()

_test_summary
