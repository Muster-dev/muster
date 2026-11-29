#!/usr/bin/env bash
# tests/test_config.sh — Tests for config loading and utilities
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/test_helpers.sh"

# Minimal color stubs (no TTY in tests)
GREEN="" YELLOW="" RED="" RESET="" BOLD="" DIM="" ACCENT="" ACCENT_BRIGHT="" WHITE=""
MUSTER_QUIET="true"
MUSTER_VERBOSE="false"

source "$MUSTER_ROOT/lib/core/logger.sh"
source "$MUSTER_ROOT/lib/core/utils.sh"
source "$MUSTER_ROOT/lib/core/config.sh"

TMPDIR=$(mktemp -d)
export HOME="${TMPDIR}/home"
mkdir -p "$HOME"
trap 'rm -rf "$TMPDIR"' EXIT

echo "  Config loading"

# Create a test deploy.json
cat > "${TMPDIR}/deploy.json" << 'EOF'
{
  "project": "test-app",
  "version": "1",
  "services": {
    "api": {
      "name": "API Server",
      "skip_deploy": false,
      "health": { "type": "http", "port": 8080, "endpoint": "/health" },
      "k8s": { "deployment": "test-api", "namespace": "production" },
      "deploy_timeout": 300,
      "deploy_mode": "update"
    },
    "redis": {
      "name": "Redis",
      "skip_deploy": false,
      "health": { "type": "tcp", "port": 6379 },
      "k8s": { "deployment": "test-redis", "namespace": "production" }
    },
    "my-svc": {
      "name": "My Service",
      "skip_deploy": false
    }
  },
  "deploy_order": ["redis", "api"]
}
EOF

CONFIG_FILE="${TMPDIR}/deploy.json"

# Test config_get
_proj=$(config_get '.project')
_test_eq "config_get reads project name" "test-app" "$_proj"

_ver=$(config_get '.version')
_test_eq "config_get reads version" "1" "$_ver"

# Test config_get nested
_health_type=$(config_get '.services.api.health.type')
_test_eq "config_get reads nested value" "http" "$_health_type"

# Test config_services
_svcs=$(config_services)
_test_contains "config_services lists api" "api" "$_svcs"
_test_contains "config_services lists redis" "redis" "$_svcs"

# Test _jq_quote for hyphenated keys
_quoted=$(_jq_quote ".services.my-svc.name")
_test_eq "_jq_quote wraps hyphenated segment" '.services["my-svc"].name' "$_quoted"

_plain=$(_jq_quote ".services.api.name")
_test_eq "_jq_quote passes simple segments unchanged" ".services.api.name" "$_plain"

# Test config_get with hyphenated key via config_get, numeric, and boolean
_hyph_name=$(config_get '.services.my-svc.name')
_test_eq "config_get reads hyphenated service key" "My Service" "$_hyph_name"

_multi_hyph=$(_jq_quote ".services.my-cool-svc.health.enabled")
_test_eq "_jq_quote handles multiple hyphens" '.services["my-cool-svc"].health.enabled' "$_multi_hyph"

_port=$(config_get '.services.api.health.port')
_test_eq "config_get reads numeric value" "8080" "$_port"

_skip=$(config_get '.services.api.skip_deploy')
_test_eq "config_get reads boolean value" "false" "$_skip"

_test_contains "config_services lists hyphenated my-svc" "my-svc" "$_svcs"

echo ""
echo "  k8s_env_for_service"

_k8s_api=$(k8s_env_for_service "api")
_test_contains "k8s_env exports deployment" "MUSTER_K8S_DEPLOYMENT=test-api" "$_k8s_api"
_test_contains "k8s_env exports namespace" "MUSTER_K8S_NAMESPACE=production" "$_k8s_api"
_test_contains "k8s_env exports service" "MUSTER_K8S_SERVICE=api" "$_k8s_api"
_test_contains "k8s_env exports deploy_timeout when set" "MUSTER_DEPLOY_TIMEOUT=300" "$_k8s_api"
_test_contains "k8s_env exports deploy_mode when set" "MUSTER_DEPLOY_MODE=update" "$_k8s_api"

_k8s_redis=$(k8s_env_for_service "redis")
_test_not_contains "k8s_env omits deploy_timeout when unset" "MUSTER_DEPLOY_TIMEOUT" "$_k8s_redis"

_k8s_none=$(k8s_env_for_service "my-svc")
_test_not_contains "k8s_env has no k8s vars when no k8s config" "MUSTER_K8S" "$_k8s_none"
_test_eq "MUSTER_START_CMD/MUSTER_DEPLOY_CMD always set (empty when unset)" "MUSTER_START_CMD=
MUSTER_DEPLOY_CMD=" "$_k8s_none"
_cfg_tmp="${CONFIG_FILE}.bak"
cp "$CONFIG_FILE" "$_cfg_tmp"
jq '.services["my-svc"].start = "python3 app.py --port 8000" | .services["my-svc"].deploy_cmd = "./k8s-deploy.sh api --env=prod"' "$_cfg_tmp" > "$CONFIG_FILE"
_test_contains "k8s_env exports start as MUSTER_START_CMD" "MUSTER_START_CMD=python3 app.py --port 8000" "$(k8s_env_for_service "my-svc")"
_test_contains "k8s_env exports deploy_cmd as MUSTER_DEPLOY_CMD" "MUSTER_DEPLOY_CMD=./k8s-deploy.sh api --env=prod" "$(k8s_env_for_service "my-svc")"
mv "$_cfg_tmp" "$CONFIG_FILE"

echo ""
echo "  k8s.kubeconfig"

_test_eq "no kubeconfig configured → none" "" "$(k8s_kubeconfig_for_service api)"
_test_not_contains "k8s_env has no KUBECONFIG when none is configured" "KUBECONFIG" "$(k8s_env_for_service api)"
_cfg_tmp="${CONFIG_FILE}.bak"
cp "$CONFIG_FILE" "$_cfg_tmp"
jq '.services.api.k8s.kubeconfig = "~/.kube/k3s.yaml"' "$_cfg_tmp" > "$CONFIG_FILE"
_test_eq "per-service raw value" "~/.kube/k3s.yaml" "$(k8s_kubeconfig_raw api)"
_test_eq "per-service, ~ expanded" "${HOME}/.kube/k3s.yaml" "$(k8s_kubeconfig_for_service api)"
_test_contains "k8s_env exports KUBECONFIG for hooks" "KUBECONFIG=${HOME}/.kube/k3s.yaml" "$(k8s_env_for_service api)"
_test_contains "remote env keeps ~ for the remote shell" "KUBECONFIG=~/.kube/k3s.yaml" "$(k8s_env_for_service api remote)"
_MUSTER_KC_ORIG="/env/kubeconfig"
_test_eq "unconfigured service resets to the user's KUBECONFIG" "KUBECONFIG=/env/kubeconfig" "$(k8s_env_for_service redis | grep '^KUBECONFIG=')"
_test_not_contains "remote unconfigured service never gets this machine's KUBECONFIG" "KUBECONFIG" "$(k8s_env_for_service redis remote)"
_MUSTER_KC_ORIG=""
_test_eq "unconfigured service, no user KUBECONFIG → empty (kubectl default)" "KUBECONFIG=" "$(k8s_env_for_service redis | grep '^KUBECONFIG=')"
jq '.k8s = {"kubeconfig": "~/a.yaml:/etc/b.yaml"} | .services.api.k8s.kubeconfig = "/srv/api.yaml"' "$_cfg_tmp" > "$CONFIG_FILE"
_test_eq "service value wins over top level" "/srv/api.yaml" "$(k8s_kubeconfig_for_service api)"
_test_eq "top-level default, each element ~ expanded" "${HOME}/a.yaml:/etc/b.yaml" "$(k8s_kubeconfig_for_service redis)"
_test_eq "project default without a service" "${HOME}/a.yaml:/etc/b.yaml" "$(k8s_kubeconfig_for_service "")"
_test_eq "k8s_kc_run sets KUBECONFIG" "/srv/api.yaml" "$(k8s_kc_run api bash -c 'printf %s "$KUBECONFIG"')"
cp "$_cfg_tmp" "$CONFIG_FILE"
_test_eq "k8s_kc_run leaves the inherited one without config" "/inherited" \
  "$(KUBECONFIG=/inherited k8s_kc_run api bash -c 'printf %s "$KUBECONFIG"')"
jq '.services.api.k8s.kubeconfig = 5' "$_cfg_tmp" > "$CONFIG_FILE"
_CONFIG_VALIDATED=""; _v_rc=0; _config_validate 2>/dev/null || _v_rc=$?
_test_eq "non-string k8s.kubeconfig fails validation" "1" "$_v_rc"
jq '.k8s = {"kubeconfig": ["x"]}' "$_cfg_tmp" > "$CONFIG_FILE"
_CONFIG_VALIDATED=""; _v_rc=0; _config_validate 2>/dev/null || _v_rc=$?
_test_eq "non-string top-level k8s.kubeconfig fails validation" "1" "$_v_rc"
jq '.k8s = {"kubeconfig": "~/.kube/config"}' "$_cfg_tmp" > "$CONFIG_FILE"
_CONFIG_VALIDATED=""; _v_rc=0; _config_validate 2>/dev/null || _v_rc=$?
_test_eq "string k8s.kubeconfig validates" "0" "$_v_rc"
_CONFIG_VALIDATED=""
mv "$_cfg_tmp" "$CONFIG_FILE"
_test_eq "_env_export_line: ~/ KUBECONFIG expands on the remote" 'export KUBECONFIG="$HOME"/.kube/config' "$(_env_export_line KUBECONFIG '~/.kube/config')"
_test_eq "_env_export_line: other values are quoted" "export A=a\\ b" "$(_env_export_line A 'a b')"
_MUSTER_KC_ORIG="/orig"; KUBECONFIG="/svc"; _hook_env_unset KUBECONFIG
_test_eq "_hook_env_unset restores the user's KUBECONFIG" "/orig" "$KUBECONFIG"
_MUSTER_KC_ORIG=""; _hook_env_unset KUBECONFIG
_test_eq "_hook_env_unset unsets it when the user had none" "unset" "${KUBECONFIG-unset}"

echo ""
echo "  Missing config"

# Test missing config file
CONFIG_FILE="${TMPDIR}/nonexistent.json"
_missing=$(config_get '.project' 2>/dev/null || echo "FAIL")
_test_eq "config_get returns empty for missing file" "FAIL" "$_missing"

_test_summary
