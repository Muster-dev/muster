#!/usr/bin/env bash
# tests/test_scanner.sh — Tests for project scanner detection
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/test_helpers.sh"

GREEN="" YELLOW="" RED="" RESET="" BOLD="" DIM="" ACCENT="" ACCENT_BRIGHT="" WHITE=""
MUSTER_QUIET="true"
MUSTER_VERBOSE="false"

TMPDIR=$(mktemp -d)
export HOME="${TMPDIR}/home"
mkdir -p "$HOME"
trap 'rm -rf "$TMPDIR"' EXIT

source "$MUSTER_ROOT/lib/core/logger.sh"
source "$MUSTER_ROOT/lib/core/utils.sh"
source "$MUSTER_ROOT/lib/core/config.sh"
source "$MUSTER_ROOT/lib/core/scanner.sh"

# Helper: extract filenames from _SCAN_FILES array ("filename|description" entries)
_scan_file_names() {
  local entry
  for entry in "${_SCAN_FILES[@]}"; do
    echo "${entry%%|*}"
  done
}

# ────────────────────────────────────────
echo "  Scanner — Docker detection"
# ────────────────────────────────────────

PROJ="${TMPDIR}/docker-project"
mkdir -p "$PROJ"
echo "FROM node:18" > "${PROJ}/Dockerfile"
echo '{"scripts":{"start":"node index.js"}}' > "${PROJ}/package.json"

scan_project "$PROJ" 2>/dev/null
_files=$(_scan_file_names)
_test_contains "detects Dockerfile" "Dockerfile" "$_files"

# ────────────────────────────────────────
echo ""
echo "  Scanner — docker-compose detection"
# ────────────────────────────────────────

PROJ="${TMPDIR}/compose-project"
mkdir -p "$PROJ"
cat > "${PROJ}/docker-compose.yml" << 'EOF'
version: '3'
services:
  api:
    build: .
  redis:
    image: redis:7
EOF

scan_project "$PROJ" 2>/dev/null
_files=$(_scan_file_names)
_test_contains "detects docker-compose.yml" "docker-compose.yml" "$_files"

# ────────────────────────────────────────
echo ""
echo "  Scanner — k8s detection"
# ────────────────────────────────────────

PROJ="${TMPDIR}/k8s-project"
mkdir -p "${PROJ}/k8s"
cat > "${PROJ}/k8s/deployment.yaml" << 'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
EOF

scan_project "$PROJ" 2>/dev/null
_files=$(_scan_file_names)
_test_contains "detects k8s manifests in subdirectory" "k8s/" "$_files"

# ────────────────────────────────────────
echo ""
echo "  Scanner — .musterignore"
# ────────────────────────────────────────

PROJ="${TMPDIR}/ignore-project"
mkdir -p "${PROJ}/archived" "${PROJ}/src"
echo "FROM node:18" > "${PROJ}/Dockerfile"
echo "old" > "${PROJ}/archived/Dockerfile.old"
echo "real" > "${PROJ}/src/app.js"
echo "archived/" > "${PROJ}/.musterignore"

scan_project "$PROJ" 2>/dev/null
_files=$(_scan_file_names)
_test_contains "includes non-ignored files" "Dockerfile" "$_files"

# ────────────────────────────────────────
echo ""
echo "  Scanner — infra service detection"
# ────────────────────────────────────────

# _is_infra_service is in templates.sh
source "$MUSTER_ROOT/lib/core/templates.sh"

_test "_is_infra_service detects redis" _is_infra_service "redis"
_test "_is_infra_service detects postgres" _is_infra_service "postgres"
_test "_is_infra_service detects mongodb" _is_infra_service "mongodb"
_test "_is_infra_service detects rabbitmq" _is_infra_service "rabbitmq"

# App services should not be infra
_is_infra=0
_is_infra_service "api" 2>/dev/null || _is_infra=$?
_test "api is not infra" test "$_is_infra" -ne 0

# ────────────────────────────────────────
echo ""
echo "  Scanner — flow-style compose ports & health inference"
# ────────────────────────────────────────

PROJ="${TMPDIR}/flow-compose"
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

scan_project "$PROJ" 2>/dev/null
_test_eq "flow compose detects api port 8080" "8080" "$(scan_get_port api)"
_test_eq "flow compose detects web port 3000" "3000" "$(scan_get_port web)"
_test_eq "flow compose detects redis port 6379" "6379" "$(scan_get_port redis)"
_test_eq "flow compose infers tcp health for api" "tcp||8080" "$(scan_infer_health api)"
_test_eq "flow compose infers tcp health for web" "tcp||3000" "$(scan_infer_health web)"
_test_eq "flow compose infers tcp health for redis" "tcp||6379" "$(scan_infer_health redis)"

# ────────────────────────────────────────
echo ""
echo "  Scanner — block compose, healthcheck, Dockerfile EXPOSE, infra defaults"
# ────────────────────────────────────────

PROJ="${TMPDIR}/block-compose"
mkdir -p "${PROJ}/svc_df" "${PROJ}/worker"
cat > "${PROJ}/docker-compose.yml" << 'EOF'
services:
  api:
    build: .
    ports:
      - "8081:8080"
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8080/health"]
  svc_df:
    build: ./svc_df
  postgres:
    image: postgres:16
  mysql:
    image: mysql:8
  mongo:
    image: mongo:7
  rabbitmq:
    image: rabbitmq:3
  worker:
    build: ./worker
EOF
printf 'FROM alpine\nEXPOSE 4000/tcp\n' > "${PROJ}/svc_df/Dockerfile"
printf 'FROM alpine\n' > "${PROJ}/worker/Dockerfile"

scan_project "$PROJ" 2>/dev/null
_test_eq "block compose extracts host port 8081" "8081" "$(scan_get_port api)"
_test_eq "compose healthcheck infers http /health" "http|/health|8080" "$(scan_infer_health api)"
_test_eq "Dockerfile EXPOSE infers tcp port 4000" "tcp||4000" "$(scan_infer_health svc_df)"
_test_eq "infra default infers postgres 5432" "tcp||5432" "$(scan_infer_health postgres)"
_test_eq "infra default infers mysql 3306" "tcp||3306" "$(scan_infer_health mysql)"
_test_eq "infra default infers mongo 27017" "tcp||27017" "$(scan_infer_health mongo)"
_test_eq "infra default infers rabbitmq 5672" "tcp||5672" "$(scan_infer_health rabbitmq)"
_test_eq "unknown port leaves health empty" "" "$(scan_infer_health worker)"

# ────────────────────────────────────────
echo ""
echo "  Scanner — k8s manifest containerPort & httpGet probe"
# ────────────────────────────────────────

PROJ="${TMPDIR}/k8s-ports"
mkdir -p "${PROJ}/k8s/api" "${PROJ}/k8s/web"
cat > "${PROJ}/k8s/api/deployment.yaml" << 'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
spec:
  template:
    spec:
      containers:
        - name: api
          ports:
            - containerPort: 9000
          readinessProbe:
            httpGet:
              path: /healthz
              port: 9000
EOF
cat > "${PROJ}/k8s/web/deployment.yaml" << 'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
spec:
  template:
    spec:
      containers:
        - name: web
          ports:
            - containerPort: 3000
EOF

scan_project "$PROJ" 2>/dev/null
_test_eq "k8s manifest httpGet probe infers http" "http|/healthz|9000" "$(scan_infer_health api)"
_test_eq "k8s manifest containerPort infers tcp" "tcp||3000" "$(scan_infer_health web)"
# _scan_hint with no hint files must not read stdin (used to hang on an open
# pipe, or detect services from whatever was piped in)
_SCAN_SERVICES=()
_scan_hint " " "redis" "redis" <<< "redis"
_test_eq "_scan_hint ignores stdin when no files" "0" "${#_SCAN_SERVICES[@]}"

# ────────────────────────────────────────
echo ""
echo "  Scanner — dev commands, compose stack, exclusions"
# ────────────────────────────────────────

_p_node="${TMPDIR}/dev-node"
mkdir -p "$_p_node"
echo '{"scripts":{"dev":"next dev"}}' > "${_p_node}/package.json"
_scan_detect_dev_cmds "$_p_node"
_test "detects Node.js dev cmd" test "${#_SCAN_DEV_CMDS[@]}" -gt 0
_test_contains "Node.js dev cmd is npm run dev" "npm run dev" "${_SCAN_DEV_CMDS[0]:-}"

_p_go="${TMPDIR}/dev-go"
mkdir -p "${_p_go}/cmd/server"
echo 'module example.com/app' > "${_p_go}/go.mod"
echo 'package main' > "${_p_go}/cmd/server/main.go"
_scan_detect_dev_cmds "$_p_go"
_test "detects Go dev cmd" test "${#_SCAN_DEV_CMDS[@]}" -gt 0
_test_contains "Go dev cmd uses go run" "go run" "${_SCAN_DEV_CMDS[0]:-}"

_p_py="${TMPDIR}/dev-py"
mkdir -p "$_p_py"
echo 'django' > "${_p_py}/requirements.txt"
: > "${_p_py}/manage.py"
_scan_detect_dev_cmds "$_p_py"
_test "detects Python dev cmd" test "${#_SCAN_DEV_CMDS[@]}" -gt 0
_test_contains "Python dev cmd uses manage.py" "manage.py" "${_SCAN_DEV_CMDS[0]:-}"

# Plain apps (no framework, no containers) → dev stack with a start command
_p_plainpy="${TMPDIR}/plainpy"
mkdir -p "$_p_plainpy"
echo 'requests' > "${_p_plainpy}/requirements.txt"
printf 'import os\nPORT = int(os.environ.get("PORT", 8000))\n' > "${_p_plainpy}/app.py"
scan_project "$_p_plainpy" 2>/dev/null
_test_eq "plain Python app → dev stack" "dev" "$_SCAN_STACK"
_test_eq "plain Python app is a service" "plainpy" "${_SCAN_SERVICES[*]}"
_test_eq "plain Python start command" "python3 app.py" "$(scan_get_dev_cmd plainpy)"
_test_eq "plain Python port from source" "8000" "$(scan_get_dev_port plainpy)"

_p_plainpy2="${TMPDIR}/plainpy2"
mkdir -p "$_p_plainpy2"
echo '[project]' > "${_p_plainpy2}/pyproject.toml"
echo 'print("worker")' > "${_p_plainpy2}/main.py"
_scan_detect_dev_cmds "$_p_plainpy2"
_test_eq "pyproject + main.py → python3 main.py, no port" "plainpy2|python3 main.py|" "${_SCAN_DEV_CMDS[0]:-}"

_p_plainnode="${TMPDIR}/plainnode"
mkdir -p "$_p_plainnode"
echo '{"name":"x","scripts":{"start":"node server.js"}}' > "${_p_plainnode}/package.json"
echo 'require("http").createServer().listen(process.env.PORT || 4000)' > "${_p_plainnode}/server.js"
scan_project "$_p_plainnode" 2>/dev/null
_test_eq "plain Node app → dev stack" "dev" "$_SCAN_STACK"
_test_eq "plain Node start command" "npm start" "$(scan_get_dev_cmd plainnode)"
_test_eq "plain Node port from listen()" "4000" "$(scan_get_dev_port plainnode)"

_p_nopkg="${TMPDIR}/nopkg"
mkdir -p "$_p_nopkg"
echo 'const http = require("http"); http.createServer().listen(3001)' > "${_p_nopkg}/index.js"
_scan_detect_dev_cmds "$_p_nopkg"
_test_eq "index.js without package.json → node index.js" "nopkg|node index.js|3001" "${_SCAN_DEV_CMDS[0]:-}"

_p_plaingo="${TMPDIR}/plaingo"
mkdir -p "$_p_plaingo"
printf 'package main\nfunc main() { http.ListenAndServe(":9090", nil) }\n' > "${_p_plaingo}/main.go"
scan_project "$_p_plaingo" 2>/dev/null
_test_eq "plain main.go → dev stack" "dev" "$_SCAN_STACK"
_test_eq "plain Go start command + port" "plaingo|go run .|9090" "${_SCAN_DEV_CMDS[0]:-}"

_p_empty="${TMPDIR}/emptyproj"
mkdir -p "$_p_empty"
scan_project "$_p_empty" 2>/dev/null
_test_eq "empty project has no stack" "" "$_SCAN_STACK"

_p_cmp="${TMPDIR}/stack-compose"
mkdir -p "$_p_cmp"
echo 'version: "3"' > "${_p_cmp}/docker-compose.yml"
scan_project "$_p_cmp" 2>/dev/null
_test_eq "scan_project sets _SCAN_STACK to compose" "compose" "$_SCAN_STACK"

_SCAN_EXCLUDES=""
_test "_scan_is_excluded excludes archived/" _scan_is_excluded "$TMPDIR" "archived/foo"
_test "_scan_is_excluded excludes deprecated/" _scan_is_excluded "$TMPDIR" "deprecated/bar"
_SCAN_EXCLUDES="node_modules .git"
_test "_scan_is_excluded respects _SCAN_EXCLUDES" _scan_is_excluded "$TMPDIR" "node_modules/foo"
_SCAN_EXCLUDES=""
_excl_rc=0
_scan_is_excluded "$TMPDIR" "src/main.go" || _excl_rc=$?
_test "_scan_is_excluded allows normal directory" test "$_excl_rc" -ne 0

echo ""
echo "  Existing deploy scripts (setup --deploy-cmd suggestions)"

_p_ds="${TMPDIR}/deploy-scripts"
mkdir -p "${_p_ds}/deploy" "${_p_ds}/scripts" "${_p_ds}/archived"
touch "${_p_ds}/deploy.sh" "${_p_ds}/k8s-deploy.sh" "${_p_ds}/deploy/prod.sh" \
  "${_p_ds}/scripts/deploy.sh" "${_p_ds}/archived/old-deploy.sh" "${_p_ds}/predeploy.txt"
printf 'build:\n\tgo build\ndeploy: build\n\t./deploy.sh\n' > "${_p_ds}/Makefile"
printf 'set shell := ["bash", "-c"]\n\ndeploy env="prod":\n    ./deploy.sh {{env}}\n' > "${_p_ds}/justfile"
echo 'version: "3"' > "${_p_ds}/docker-compose.yml"
scan_project "$_p_ds" 2>/dev/null
_ds_all=$(printf '%s\n' ${_SCAN_DEPLOY_SCRIPTS[@]+"${_SCAN_DEPLOY_SCRIPTS[@]}"})
_test_contains "detects deploy.sh" "./deploy.sh|deploy.sh" "$_ds_all"
_test_contains "detects *-deploy.sh" "./k8s-deploy.sh|k8s-deploy.sh" "$_ds_all"
_test_contains "detects deploy/*.sh" "./deploy/prod.sh|deploy/prod.sh" "$_ds_all"
_test_contains "detects scripts/deploy.sh" "./scripts/deploy.sh|scripts/deploy.sh" "$_ds_all"
_test_contains "detects a Makefile deploy: target" "make deploy|Makefile" "$_ds_all"
_test_contains "detects a justfile deploy recipe (with params)" "just deploy|justfile" "$_ds_all"
_test_not_contains "skips archived/ scripts" "old-deploy" "$_ds_all"
_test_eq "deploy scripts don't change the stack" "compose" "$_SCAN_STACK"

_p_nods="${TMPDIR}/no-deploy-scripts"
mkdir -p "$_p_nods"
printf 'deploy_dir := out\npredeploy:\n\techo\n' > "${_p_nods}/Makefile"
printf 'deployer := "x"\n' > "${_p_nods}/justfile"
scan_project "$_p_nods" 2>/dev/null
_test_eq "no deploy target/recipe → nothing found" "0" "${#_SCAN_DEPLOY_SCRIPTS[@]}"

_test_summary
