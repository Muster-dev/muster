#!/usr/bin/env bash
# tests/test_ask_byo.sh — muster ask --provider (bring your own AI) against
# mock providers (tests/fixtures/mock_ai.py: Anthropic, OpenAI, Ollama formats)
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MUSTER_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test_helpers.sh"

if ! command -v python3 >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  echo "  (skipped: needs python3 and jq)"
  exit 0
fi

TMP=$(mktemp -d)
SRV_PID=""
cleanup() {
  [[ -n "$SRV_PID" ]] && kill "$SRV_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# Never touch the real home directory or keychain; no Fleet Cloud login
export HOME="$TMP/home"
mkdir -p "$HOME" "$TMP/bin" "$TMP/tmp"
export TMPDIR="$TMP/tmp"
export MUSTER_CLOUD_NO_KEYCHAIN=1 MUSTER_NO_VERIFY=true MUSTER_NO_BROWSER=1 NO_COLOR=1 MUSTER_AI_RETRY_DELAY=0
unset MUSTER_TOKEN MUSTER_ASK_FAILURE_SERVICE MUSTER_ASK_FAILURE_EXIT MUSTER_ASK_FAILURE_LOG
unset OPENAI_API_KEY ANTHROPIC_API_KEY MUSTER_AI_API_KEY MUSTER_AI_PROVIDER MUSTER_AI_MODEL MUSTER_AI_BASE_URL

# curl wrapper: records every argv, so we can prove keys never reach it
REAL_CURL=$(command -v curl)
cat > "$TMP/bin/curl" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TMP/curl_argv"
exec "$REAL_CURL" "\$@"
STUB
chmod +x "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"

M="$MUSTER_ROOT/bin/muster"
LOG="$TMP/requests.ndjson"
MARK="$TMP/rolled-back"
AKEY="sk-ant-api03-testkeyAAAAbbbbCCCCdddd1234"
OKEY="sk-proj-testkeyEEEEffffGGGGhhhh5678"

start_ai() {
  [[ -n "$SRV_PID" ]] && kill "$SRV_PID" 2>/dev/null || true
  : > "$LOG"
  : > "$TMP/curl_argv"
  rm -f "$MARK"
  PORT=$((20000 + RANDOM % 20000))
  MODE="$1" LOG="$LOG" python3 "$SCRIPT_DIR/fixtures/mock_ai.py" "$PORT" &
  SRV_PID=$!
  disown "$SRV_PID" 2>/dev/null || true
  BASE="http://127.0.0.1:${PORT}"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    "$REAL_CURL" -s -o /dev/null "${BASE}/healthz" && return 0
    sleep 0.2
  done
  return 1
}
nreq() { wc -l < "$LOG" | tr -d ' '; }
bodies() { jq -c .body "$LOG"; }

# ── Project with a failed deploy that leaks secrets in its logs ──
mkdir -p "$TMP/p"
cd "$TMP/p"
git init -q .
"$M" setup --services api,web --stack bare --health api=none --health web=none --name shop --force >/dev/null 2>&1
printf '#!/usr/bin/env bash\necho "connecting with DB_PASSWORD=hunter2hunter2 to postgres://app:pgS3cret@db/app"\nexit 1\n' > .muster/hooks/api/deploy.sh
printf '#!/usr/bin/env bash\necho rolled > "%s"\necho "api rolled back"\n' "$MARK" > .muster/hooks/api/rollback.sh
printf '#!/usr/bin/env bash\necho "live: retrying with DB_PASSWORD=hunter2hunter2 token ghp_abcdefghijklmnopqrstuvwxyz0123456789"\n' > .muster/hooks/api/logs.sh
chmod +x .muster/hooks/api/*.sh
printf 'APP_SIGNING_VALUE=zebra-banana-42\nPORT=3000\n' > .env
"$M" hooks approve --yes >/dev/null 2>&1
"$M" deploy api </dev/null >/dev/null 2>&1 || true

echo "  Configuration errors"
out=$("$M" ask --yes --provider anthropic "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "missing key exits 1" "1" "$rc"
_test_contains "missing key names ANTHROPIC_API_KEY" "ANTHROPIC_API_KEY" "$out"
_test_contains "missing key suggests the keychain" "ai.api_key set" "$out"
_test_not_contains "no Fleet Cloud login asked for" "muster cloud login" "$out"
out=$("$M" ask --json --yes --provider openai "why?" </dev/null 2>/dev/null) && rc=0 || rc=$?
_test_eq "missing key --json code" "missing_api_key" "$(printf '%s\n' "$out" | jq -r .error)"
out=$("$M" ask --yes --provider gemini "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "unknown provider" "Unknown provider: gemini" "$out"
out=$("$M" ask --yes --provider openai-compatible --model m "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "openai-compatible needs --base-url" "needs --base-url" "$out"
out=$("$M" ask --yes --model gpt-5 "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "--model needs --provider" "need --provider" "$out"
out=$(MUSTER_AI_API_KEY="$OKEY" "$M" ask --yes --provider openai-compatible --model m --base-url http://example.com/v1 "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "no key over plain http to another host" "Refusing to send an API key over plain http" "$out"
_test_not_contains "key not printed" "$OKEY" "$out"

echo "  Consent and kill switch"
start_ai normal
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --provider anthropic --base-url "$BASE" "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "no consent (non-TTY) exits 1" "1" "$rc"
_test_contains "consent names the provider" "Anthropic" "$out"
_test_eq "nothing sent without consent" "0" "$(nreq)"
"$M" settings --global assistant off >/dev/null 2>&1
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "kill switch disables BYO too" "1" "$rc"
_test_contains "kill switch message" "turned off" "$out"
_test_eq "nothing sent when disabled" "0" "$(nreq)"
"$M" settings --global assistant on >/dev/null 2>&1

echo "  Anthropic: read tools run, actions declined without a terminal"
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "why did api fail?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "exits 0" "0" "$rc"
_test_eq "consent stored per provider" "true" "$(jq -r '.providers.anthropic.consent' .muster/assistant.json)"
_test_eq "hosted consent not implied" "null" "$(jq -r '.consent' .muster/assistant.json)"
_test_contains "banner names provider and model" "your own AI · anthropic · claude-opus-5-5" "$out"
_test_contains "says where data goes" "127.0.0.1" "$out"
_test_contains "streams text" "Let me check the status first." "$out"
_test_not_contains "markdown rendered" "**" "$out"
_test_contains "dim read line" "Reading api logs" "$out"
_test_contains "client-written approval summary" "Roll back api to the previous version" "$out"
_test_contains "declined without terminal" "Declined (no terminal" "$out"
_test "rollback hook did not run" bash -c "[[ ! -f '$MARK' ]]"
_test_eq "three requests (two tool rounds)" "3" "$(nreq)"
_test_eq "x-api-key header" "$AKEY" "$(jq -r .xkey "$LOG" | sed -n 1p)"
_test_eq "anthropic-version header" "2026-10-21" "$(jq -r .version "$LOG" | sed -n 1p)"
_test_eq "no X-Muster-Client to third parties" "" "$(jq -r .client "$LOG" | sort -u | tr -d '\n')"
r1=$(jq -c .body "$LOG" | sed -n 1p)
_test_eq "default model" "claude-opus-5-5" "$(printf '%s' "$r1" | jq -r .model)"
_test_eq "streaming" "true" "$(printf '%s' "$r1" | jq -r .stream)"
_test_eq "hosted tool set (15 tools)" "15" "$(printf '%s' "$r1" | jq '.tools | length')"
_test_contains "system prompt has muster concepts" "deploy framework" "$(printf '%s' "$r1" | jq -r .system)"
_test_contains "system prompt carries the failure context" '"failure"' "$(printf '%s' "$r1" | jq -r .system)"
_test_eq "no temperature sent" "null" "$(printf '%s' "$r1" | jq -r .temperature)"
r2=$(jq -c .body "$LOG" | sed -n 2p)
_test_eq "thinking block echoed with its signature" "sig123" "$(printf '%s' "$r2" | jq -r '.messages[1].content[0].signature')"
_test_eq "tool_use input reassembled from deltas" "api" "$(printf '%s' "$r2" | jq -r '.messages[1].content[] | select(.id == "tu_logs") | .input.service')"
_test_eq "both results in one user message" "tu_status,tu_logs" "$(printf '%s' "$r2" | jq -r '.messages[2].content | map(.tool_use_id) | join(",")')"
r3=$(jq -c .body "$LOG" | sed -n 3p)
_test_eq "declined action is_error" "true" "$(printf '%s' "$r3" | jq -r '.messages[4].content[0].is_error')"
_test_eq "declined action content" "The user declined this action." "$(printf '%s' "$r3" | jq -r '.messages[4].content[0].content')"

echo "  Redaction before anything reaches the provider"
all=$(bodies)
_test_contains "logs result reached the provider" "DB_PASSWORD=" "$all"
_test_not_contains "no DB password" "hunter2hunter2" "$all"
_test_not_contains "no URL password" "pgS3cret" "$all"
_test_not_contains "no GitHub token" "ghp_abcdefghij" "$all"
_test_contains "masked marker present" "‹redacted›" "$all"
start_ai normal
ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "is zebra-banana-42 related?" </dev/null >/dev/null 2>&1 || true
_test_not_contains "the question is redacted too (.env value)" "zebra-banana-42" "$(bodies)"

echo "  Keys never in argv, output or files"
start_ai normal
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "why?" </dev/null 2>&1) || true
_test "curl was called" test -s "$TMP/curl_argv"
_test_not_contains "key not in any curl argv" "$AKEY" "$(cat "$TMP/curl_argv")"
_test_not_contains "key not in output" "$AKEY" "$out"
_test "key not in project files or logs" bash -c "! grep -rqF '$AKEY' '$TMP/p'"
_test "key not in ~/.muster" bash -c "! grep -rqF '$AKEY' '$HOME/.muster'"
_test_eq "temp dir (0600 header file) removed" "" "$(ls "$TMPDIR" | grep muster-ask || true)"

echo "  --allow-actions"
start_ai normal
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --allow-actions --provider anthropic --base-url "$BASE" "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "exits 0" "0" "$rc"
_test_file_exists "rollback hook ran" "$MARK"
_test_contains "action output sent back" "rolled back" "$(jq -c .body "$LOG" | sed -n 3p | jq -r '.messages[4].content[0].content')"

echo "  --read-only"
start_ai normal
ANTHROPIC_API_KEY="$AKEY" "$M" ask --read-only --allow-actions --provider anthropic --base-url "$BASE" "why?" </dev/null >/dev/null 2>&1 || true
_test "read-only never runs actions" bash -c "[[ ! -f '$MARK' ]]"

echo "  OpenAI (Chat Completions)"
start_ai normal
out=$(OPENAI_API_KEY="$OKEY" "$M" ask --yes --provider openai --base-url "$BASE/v1" "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "exits 0" "0" "$rc"
_test_eq "bearer key" "Bearer $OKEY" "$(jq -r .auth "$LOG" | sed -n 1p)"
r1=$(jq -c .body "$LOG" | sed -n 1p)
_test_eq "system message first" "system" "$(printf '%s' "$r1" | jq -r '.messages[0].role')"
_test_eq "function tools" "function" "$(printf '%s' "$r1" | jq -r '.tools[0].type')"
_test_eq "max_completion_tokens + usage" "16000|true" "$(printf '%s' "$r1" | jq -r '"\(.max_completion_tokens)|\(.stream_options.include_usage)"')"
r2=$(jq -c .body "$LOG" | sed -n 2p)
_test_eq "assistant tool_calls reassembled" '{"service": "api", "lines": 20}' "$(printf '%s' "$r2" | jq -r '.messages[2].tool_calls[1].function.arguments')"
_test_eq "one tool message per result" "tool,tool" "$(printf '%s' "$r2" | jq -r '[.messages[3:][] | .role] | join(",")')"
_test_contains "streams text" "Let me check the status first." "$out"
_test_not_contains "redacted (openai)" "hunter2hunter2" "$(bodies)"
_test_not_contains "key not in curl argv (openai)" "$OKEY" "$(cat "$TMP/curl_argv")"

echo "  openai-compatible"
start_ai normal
out=$(MUSTER_AI_API_KEY="$OKEY" "$M" ask --yes --provider openai-compatible --base-url "$BASE/v1" --model some/model "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "exits 0" "0" "$rc"
r1=$(jq -c .body "$LOG" | sed -n 1p)
_test_eq "model from --model" "some/model" "$(printf '%s' "$r1" | jq -r .model)"
_test_eq "no max tokens unless configured" "null|null" "$(printf '%s' "$r1" | jq -r '"\(.max_tokens)|\(.max_completion_tokens)"')"
start_ai normal
"$M" ask --yes --provider openai-compatible --base-url "$BASE/v1" --model local "why?" </dev/null >/dev/null 2>&1 && rc=0 || rc=$?
_test_eq "works without a key (LM Studio style)" "0" "$rc"
_test_eq "no auth header without a key" "" "$(jq -r .auth "$LOG" | sort -u | tr -d '\n')"

echo "  Ollama (native, offline)"
start_ai normal
out=$("$M" ask --yes --provider ollama --model qwen3 --base-url "$BASE" "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "exits 0 without any key" "0" "$rc"
_test_contains "says nothing leaves the machine" "nothing leaves it" "$out"
_test_eq "native chat endpoint" "/api/chat" "$(jq -r .path "$LOG" | sort -u)"
r1=$(jq -c .body "$LOG" | sed -n 1p)
_test_eq "num_ctx raised" "16384" "$(printf '%s' "$r1" | jq -r .options.num_ctx)"
r2=$(jq -c .body "$LOG" | sed -n 2p)
_test_eq "tool results carry tool_name" "muster_status,muster_logs" "$(printf '%s' "$r2" | jq -r '[.messages[3:][] | .tool_name] | join(",")')"
_test_eq "assistant tool_calls keep object arguments" "api" "$(printf '%s' "$r2" | jq -r '.messages[2].tool_calls[1].function.arguments.service')"
_test "only localhost was contacted" bash -c "! grep -v '127.0.0.1' '$TMP/curl_argv' | grep -q 'http'"
_test_not_contains "redacted (ollama)" "hunter2hunter2" "$(bodies)"

echo "  --json event shapes (muster-tui)"
start_ai normal
out=$(printf '{"approve":"tu_rb"}\n' | ANTHROPIC_API_KEY="$AKEY" "$M" ask --json --provider anthropic --base-url "$BASE" "why did api fail?" 2>/dev/null) && rc=0 || rc=$?
_test_eq "exits 0" "0" "$rc"
_test "every stdout line is JSON" bash -c 'printf "%s\n" "$1" | jq -e -s "length > 0" >/dev/null' _ "$out"
sess=$(printf '%s\n' "$out" | jq -c 'select(.type == "session")')
_test_eq "session plan byo" "byo" "$(printf '%s' "$sess" | jq -r .plan)"
_test_eq "session provider/model" "anthropic/claude-opus-5-5" "$(printf '%s' "$sess" | jq -r '.provider + "/" + .model')"
_test_eq "no remaining_sessions" "false" "$(printf '%s' "$sess" | jq 'has("remaining_sessions")')"
types=$(printf '%s\n' "$out" | jq -r .type | tr '\n' ' ')
for t in text tool_request tool_running approval_needed tool_result turn_end awaiting_input done; do
  _test_contains "$t event" "$t" "$types"
done
_test_eq "tool_request kind decided by the client" "read,read,action" "$(printf '%s\n' "$out" | jq -r 'select(.type == "tool_request") | .kind' | paste -sd, -)"
_test_eq "turn_end usage shape" "50|42|7" "$(printf '%s\n' "$out" | jq -r 'select(.type == "turn_end") | "\(.usage.input_tokens)|\(.usage.output_tokens)|\(.usage.cache_read_input_tokens)"' | sed -n 1p)"
_test_eq "approval_needed names the rollback" "tu_rb" "$(printf '%s\n' "$out" | jq -r 'select(.type == "approval_needed") | .tool_use_id')"
_test_file_exists "approved via stdin → rollback ran" "$MARK"
_test_eq "done ok" "true" "$(printf '%s\n' "$out" | jq -r 'select(.type == "done") | .ok')"

echo "  Input validation (client decides, not the model)"
start_ai badtools
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --allow-actions --provider anthropic --base-url "$BASE" "x" </dev/null 2>&1) && rc=0 || rc=$?
res=$(jq -c .body "$LOG" | sed -n 2p | jq -c '.messages[2].content')
_test_contains "unknown tool rejected" "Unknown tool: rm_rf" "$(printf '%s' "$res" | jq -r '.[] | select(.tool_use_id == "b1") | .content')"
_test_contains "unknown service rejected" "Unknown service: nope" "$(printf '%s' "$res" | jq -r '.[] | select(.tool_use_id == "b2") | .content')"
_test_contains "shell metacharacters rejected" "metacharacters" "$(printf '%s' "$res" | jq -r '.[] | select(.tool_use_id == "b3") | .content')"
_test_eq "all rejections are errors" "true,true,true" "$(printf '%s' "$res" | jq -r 'map(.is_error | tostring) | join(",")')"
_test "nothing ran" bash -c "[[ ! -f '$MARK' ]]"

start_ai trunc
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --provider anthropic --base-url "$BASE" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "cut-off tool input refused" "not valid JSON" "$(jq -c .body "$LOG" | sed -n 2p | jq -r '.messages[2].content[0].content')"
_test_eq "cut-off tool_use sent back with an object input" "{}" "$(jq -c .body "$LOG" | sed -n 2p | jq -c '.messages[1].content[1].input')"

echo "  Limits"
start_ai normal
out=$(MUSTER_AI_MAX_TURNS=1 ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "turn limit exits 1" "1" "$rc"
_test_contains "turn limit message" "Stopped after 1 tool rounds" "$out"
start_ai normal
MUSTER_AI_MAX_TOKENS=999 MUSTER_AI_EFFORT=low ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "x" </dev/null >/dev/null 2>&1 || true
_test_eq "max_tokens and effort configurable" "999|low" "$(jq -c .body "$LOG" | sed -n 1p | jq -r '"\(.max_tokens)|\(.output_config.effort)"')"

echo "  Provider errors"
start_ai 401
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "401 exits 1" "1" "$rc"
_test_contains "401 message" "Anthropic rejected the API key (HTTP 401)" "$out"
_test_contains "401 says where the key came from" "ANTHROPIC_API_KEY" "$out"
_test_not_contains "401 never prints the key" "$AKEY" "$out"
_test_eq "401 not retried" "1" "$(nreq)"

start_ai 404
out=$("$M" ask --yes --provider ollama --model nosuchmodel --base-url "$BASE" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "404 exits 1" "1" "$rc"
_test_contains "ollama 404 suggests ollama pull" "ollama pull nosuchmodel" "$out"

start_ai 400
out=$(OPENAI_API_KEY="$OKEY" "$M" ask --json --yes --provider openai --base-url "$BASE/v1" "x" </dev/null 2>/dev/null) && rc=0 || rc=$?
_test_eq "400 --json provider_error" "provider_error" "$(printf '%s\n' "$out" | jq -r 'select(.type == "error") | .error')"
_test_contains "400 passes the provider message" "context length exceeded" "$(printf '%s\n' "$out" | jq -r 'select(.type == "error") | .message')"

start_ai 429once
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --yes --provider anthropic --base-url "$BASE" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "429 then success exits 0" "0" "$rc"
_test_contains "429 retried" "retrying" "$out"
_test_eq "429 retried once, then the full loop" "4" "$(nreq)"

start_ai 500
out=$(ANTHROPIC_API_KEY="$AKEY" "$M" ask --json --yes --provider anthropic --base-url "$BASE" "x" </dev/null 2>/dev/null) && rc=0 || rc=$?
_test_eq "persistent 503 exits 1" "1" "$rc"
_test_eq "503 → provider_unavailable" "provider_unavailable" "$(printf '%s\n' "$out" | jq -r 'select(.type == "error") | .error')"
_test_eq "retrying events" "2" "$(printf '%s\n' "$out" | jq -r 'select(.type == "retrying") | .attempt' | wc -l | tr -d ' ')"
_test_eq "3 attempts" "3" "$(nreq)"

start_ai dropped
out=$(OPENAI_API_KEY="$OKEY" "$M" ask --yes --provider openai --base-url "$BASE/v1" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "dropped stream exits 1" "1" "$rc"
_test_contains "dropped stream message" "dropped before the answer finished" "$out"

kill "$SRV_PID" 2>/dev/null || true
SRV_PID=""
out=$("$M" ask --yes --provider ollama --base-url "http://127.0.0.1:1" "x" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "ollama not running exits 1" "1" "$rc"
_test_contains "ollama not running hint" "ollama serve" "$out"

echo "  Settings and stored keys"
out=$("$M" settings --global ai.api_key 2>&1) && rc=0 || rc=$?
_test_contains "api_key needs a provider first" "ai.provider" "$out"
"$M" settings --global ai.provider anthropic >/dev/null 2>&1
_test_eq "ai.provider saved" "anthropic" "$(jq -r '.ai.provider' "$HOME/.muster/settings.json")"
out=$("$M" settings --global ai.api_key "$AKEY" 2>&1) && rc=0 || rc=$?
_test_eq "key on the command line refused" "1" "$rc"
printf '%s' "$AKEY" | "$M" settings --global ai.api_key set >/dev/null 2>&1
_test_eq "key file is 0600" "600" "$(_file_mode "$HOME/.muster/tokens/ai.json")"
_test "key not in settings.json" bash -c "! grep -qF '$AKEY' '$HOME/.muster/settings.json'"
_test_contains "ai.api_key shows status only" "set for anthropic" "$("$M" settings --global ai.api_key 2>&1)"
_test_not_contains "status doesn't print the key" "$AKEY" "$("$M" settings --global ai.api_key 2>&1)"
"$M" settings --global ai.base_url "http://127.0.0.1:9/" >/dev/null 2>&1
_test_eq "ai.base_url saved without trailing slash" "http://127.0.0.1:9" "$(jq -r '.ai.base_url' "$HOME/.muster/settings.json")"
start_ai normal
"$M" settings --global ai.base_url "$BASE" >/dev/null 2>&1
out=$("$M" ask --yes "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_eq "plain muster ask uses ai.provider" "0" "$rc"
_test_eq "stored key used" "$AKEY" "$(jq -r .xkey "$LOG" | sed -n 1p)"
_test_not_contains "stored key not in curl argv" "$AKEY" "$(cat "$TMP/curl_argv")"
out=$("$M" ask --yes --provider muster "why?" </dev/null 2>&1) && rc=0 || rc=$?
_test_contains "--provider muster forces hosted (needs login)" "muster cloud login" "$out"
"$M" settings --global ai.api_key off >/dev/null 2>&1
_test_contains "key removed" "not set for anthropic" "$("$M" settings --global ai.api_key 2>&1)"
"$M" settings --global ai.provider off >/dev/null 2>&1
_test_eq "ai.provider cleared" "null" "$(jq -r '.ai.provider' "$HOME/.muster/settings.json")"

_test_summary
