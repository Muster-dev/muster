#!/usr/bin/env bash
# muster/lib/commands/ask_byo.sh — `muster ask --provider …` (bring your own AI)
#
# The agent loop runs on this machine against the user's own provider:
#   anthropic          Messages API, streaming (POST {base}/v1/messages)
#   openai             Chat Completions, streaming (POST {base}/chat/completions)
#   openai-compatible  the same wire format at --base-url (OpenRouter, LM Studio, vLLM, Groq…)
#   ollama             native chat API, streaming NDJSON (POST {base}/api/chat), works offline
#
# Tools, validation, approvals, redaction and --server remote mapping are the
# ones hosted mode uses (_ask_run_tool in ask.sh): the model only proposes,
# the client decides read vs action. --json emits the hosted NDJSON event
# shapes (session plan "byo", text, tool_request, turn_end, …).
#
# Sourced by lib/commands/ask.sh (needs its helpers) and lib/core/ai_provider.sh.

_BYO_SESSION=""
_BYO_TURN=""            # assembled turn JSON (file)
_BYO_FAIL_REASON=""     # last transient failure, for the final message
_BYO_RETRY_AFTER=""

# Live view of the stream: one record per text delta.
#   T<TAB>delta escaped for printf %b<TAB>{"type":"text","delta":…}
#   E<TAB>message (an error event inside a 200 stream)
# Control characters are stripped so the provider can't drive the terminal.
# shellcheck disable=SC2016
_BYO_LIVE_JQ='
def clean: tostring | explode | map(select(. == 9 or . == 10 or (. >= 32 and . != 127))) | implode;
def esc: gsub("\\\\"; "\\\\") | gsub("\n"; "\\n") | gsub("\t"; "\\t");
rtrimstr("\r") as $l
| (if $d == "ollama" then ($l | try fromjson catch null)
   elif ($l | startswith("data:")) then ($l | ltrimstr("data:") | ltrimstr(" ") | try fromjson catch null)
   else null end) as $e
| if ($e | type) != "object" then empty
  else
    (if $d == "anthropic" then
       (if $e.type == "content_block_delta" and $e.delta.type == "text_delta" then ["T", $e.delta.text]
        elif $e.type == "error" then ["E", ($e.error.message // $e.error.type // "error")]
        else empty end)
     elif $d == "openai" then
       (if $e.error then ["E", ($e.error.message // $e.error)]
        else (($e.choices // [])[0].delta.content // empty | strings | select(length > 0) | ["T", .]) end)
     else
       (if $e.error then ["E", $e.error]
        else ($e.message.content // empty | strings | select(length > 0) | ["T", .]) end)
     end)
    | (.[1] | clean) as $t
    | if .[0] == "T" then "T\t" + ($t | esc) + "\t" + ({type: "text", delta: $t} | tojson)
      else "E\t" + ($t | esc | .[0:300]) + "\t" end
  end
'

# Whole stream → one turn:
#   {hist, text, tools: [{id, name, input, bad}], stop, usage, error, error_type, complete}
# hist is the assistant message to append to the conversation, in the
# provider's own format (Anthropic blocks are kept unchanged, thinking
# signatures included).
# shellcheck disable=SC2016
_BYO_ASSEMBLE_JQ='
def ev: rtrimstr("\r") as $l
  | if $d == "ollama" then ($l | try fromjson catch null)
    elif ($l | startswith("data:")) then ($l | ltrimstr("data:") | ltrimstr(" ") | if . == "[DONE]" then null else (try fromjson catch null) end)
    else null end
  | select(type == "object");
def nums: with_entries(select(.value | type == "number"));
def parsed($s): if $s == "" then {ok: true, v: {}} else ($s | try {ok: true, v: fromjson} catch {ok: false, v: null}) end;
[inputs | ev] as $ev
| if $d == "anthropic" then
    ($ev | reduce .[] as $e ({b: {}, o: [], stop: null, usage: {}, err: null, et: "", done: false};
      if $e.type == "message_start" then .usage = (($e.message.usage // {}) | nums)
      elif $e.type == "content_block_start" then ($e.index | tostring) as $i
        | .b[$i] = $e.content_block | .o += [$i]
        | if $e.content_block.type == "tool_use" then .b[$i]._pj = "" else . end
      elif $e.type == "content_block_delta" then ($e.index | tostring) as $i
        | if $e.delta.type == "text_delta" then .b[$i].text = ((.b[$i].text // "") + $e.delta.text)
          elif $e.delta.type == "thinking_delta" then .b[$i].thinking = ((.b[$i].thinking // "") + $e.delta.thinking)
          elif $e.delta.type == "signature_delta" then .b[$i].signature = ((.b[$i].signature // "") + $e.delta.signature)
          elif $e.delta.type == "input_json_delta" then .b[$i]._pj = ((.b[$i]._pj // "") + $e.delta.partial_json)
          else . end
      elif $e.type == "message_delta" then .stop = ($e.delta.stop_reason // .stop) | .usage += (($e.usage // {}) | nums)
      elif $e.type == "message_stop" then .done = true
      elif $e.type == "error" then .err = ($e.error.message // $e.error.type // "error") | .et = ($e.error.type // "")
      else . end)) as $s
    | [$s.o[] as $i | $s.b[$i]
       | if .type == "tool_use" then
           parsed(._pj // "") as $p
           | (if ($p.v | type) == "object" and (._pj // "") != "" then $p.v else (.input // {}) end) as $in
           | del(._pj) | .input = (if ($in | type) == "object" then $in else {} end)
           | ._bad = (($p.ok | not) or (($p.v | type) != "object"))
         else . end] as $blocks
    | {hist: {role: "assistant", content: [$blocks[] | del(._bad)]},
       text: ([$blocks[] | select(.type == "text") | .text] | join("")),
       tools: [$blocks[] | select(.type == "tool_use") | {id, name, input, bad: ._bad}],
       stop: ($s.stop // ""),
       usage: {input_tokens: ($s.usage.input_tokens // 0), output_tokens: ($s.usage.output_tokens // 0),
               cache_read_input_tokens: ($s.usage.cache_read_input_tokens // 0)},
       error: $s.err, error_type: $s.et, complete: $s.done}
  elif $d == "openai" then
    ([$ev[] | select(.error)] | first // null) as $er
    | [$ev[] | (.choices // [])[0] // empty] as $ch
    | ([$ch[] | .delta.content // empty | strings] | join("")) as $text
    | ([$ch[] | .finish_reason // empty | strings] | last // "") as $fr
    | ([$ev[] | .usage // empty | objects] | last // {}) as $u
    | (reduce ([$ch[] | .delta.tool_calls // empty | .[]?]) [] as $t ({o: [], m: {}};
        (if ($t.index | type) == "number" then ($t.index | tostring) else ("id:" + ($t.id // "x")) end) as $k
        | (if .m[$k] == null then (.o += [$k] | .m[$k] = {id: "", name: "", args: ""}) else . end)
        | .m[$k].id = (if (($t.id // "") | length) > 0 then $t.id else .m[$k].id end)
        | .m[$k].name += ($t.function.name // "")
        | .m[$k].args += ($t.function.arguments // "" | if type == "string" then . else tojson end))) as $acc
    | [$acc.o | to_entries[] | .key as $n | $acc.m[.value]
       | {id: (if .id == "" then ($pfx + ($n | tostring)) else .id end), name, args}
       | . as $c | parsed($c.args) as $p
       | {id: $c.id, name: $c.name,
          input: (if ($p.v | type) == "object" then $p.v else {} end),
          bad: (($p.ok | not) or (($p.v | type) != "object")),
          args: (if ($p.v | type) == "object" then (if $c.args == "" then "{}" else $c.args end) else "{}" end)}] as $tools
    | {hist: ({role: "assistant", content: (if $text == "" then null else $text end)}
              + (if ($tools | length) > 0 then {tool_calls: [$tools[] | {id, type: "function", function: {name, arguments: .args}}]} else {} end)),
       text: $text,
       tools: [$tools[] | {id, name, input, bad}],
       stop: (if ($tools | length) > 0 and $fr != "length" then "tool_use"
              else ({"stop": "end_turn", "tool_calls": "tool_use", "function_call": "tool_use", "length": "max_tokens", "content_filter": "refusal"} | .[$fr]) // $fr end),
       usage: {input_tokens: ($u.prompt_tokens // 0), output_tokens: ($u.completion_tokens // 0),
               cache_read_input_tokens: ($u.prompt_tokens_details.cached_tokens // 0)},
       error: (if $er == null then null else ($er.error.message // ($er.error | tostring)) end),
       error_type: (if $er == null then "" else (($er.error.type // $er.error.code // "") | tostring) end),
       complete: ($fr != "")}
  else
    ([$ev[] | select(.error)] | first // null) as $er
    | ([$ev[] | .message.content // empty | strings] | join("")) as $text
    | [$ev[] | .message.tool_calls // empty | .[]?] as $tc
    | ([$ev[] | select(.done == true)] | last // null) as $fin
    | [$tc | to_entries[] | .key as $n | .value
       | (.function.arguments // {}) as $a
       | (if ($a | type) == "string" then parsed($a) else {ok: true, v: $a} end) as $p
       | {id: ($pfx + ($n | tostring)), name: (.function.name // ""),
          input: (if ($p.v | type) == "object" then $p.v else {} end),
          bad: (($p.ok | not) or (($p.v | type) != "object"))}] as $tools
    | {hist: ({role: "assistant", content: $text}
              + (if ($tools | length) > 0 then {tool_calls: [$tools[] | {function: {name, arguments: .input}}]} else {} end)),
       text: $text, tools: $tools,
       stop: (if $fin == null then "" elif ($tools | length) > 0 then "tool_use"
              elif $fin.done_reason == "length" then "max_tokens" else "end_turn" end),
       usage: {input_tokens: ($fin.prompt_eval_count // 0), output_tokens: ($fin.eval_count // 0), cache_read_input_tokens: 0},
       error: (if $er == null then null else ($er.error | tostring) end), error_type: "",
       complete: ($fin != null)}
  end
'

# ── Labels ──

_byo_provider_label() {
  case "$1" in
    anthropic) printf 'Anthropic' ;;
    openai) printf 'OpenAI' ;;
    ollama) printf 'Ollama' ;;
    *) printf 'your provider' ;;
  esac
}

# "OpenAI (api.openai.com)" / "Ollama on this machine (localhost:11434)"
_byo_dest_label() {
  local host
  host=$(_ai_url_host "$AI_BASE_URL")
  if _ai_url_is_local "$AI_BASE_URL"; then
    printf '%s on this machine (%s)' "$(_byo_provider_label "$AI_PROVIDER")" "$host"
  else
    printf '%s (%s)' "$(_byo_provider_label "$AI_PROVIDER")" "$host"
  fi
}

# Approval summary, written by the client (never taken from the model)
_byo_summary() {
  local name="$1" input="$2"
  printf '%s' "$input" | jq -r --arg n "$name" '
    (.service // "" | tostring) as $s
    | if $n == "muster_deploy" then
        ((.services // []) | if type == "array" and length > 0 then map(tostring) | join(", ") else "all services" end) as $l
        | (if .dry_run == true then "Preview a deploy of " + $l else "Deploy " + $l end)
      elif $n == "muster_rollback" then "Roll back " + $s + " to the previous version"
      elif $n == "muster_restart" then "Restart " + $s
      elif $n == "muster_promote" then
        (if .full == true then "Promote the " + $s + " rollout to 100%"
         elif .to != null then "Promote the " + $s + " rollout to " + (.to | tostring) + "%"
         else "Promote the " + $s + " rollout to its next step" end)
      elif $n == "muster_abort" then "Abort the " + $s + " rollout (all traffic back to stable)"
      elif $n == "propose_hook_edit" then "Edit the " + $s + " " + (.hook // "" | tostring) + " hook"
      else $n end' 2>/dev/null | LC_ALL=C tr -d '\000-\010\013-\037\177' | cut -c1-200
}

# ── Conversation state (provider-native message list) ──

# Append a JSON value from a file: an object is one message, an array many
_byo_append() {
  local f="$1" msgs="$_ASK_TMP/msgs.json"
  jq --slurpfile n "$f" '. + ($n[0] | if type == "array" then . else [.] end)' "$msgs" > "$msgs.tmp" &&
    mv "$msgs.tmp" "$msgs"
}

# Add the (redacted) user message
_byo_add_user() {
  local q="$1" red
  red=$(printf '%s' "$q" | redact_text "$_ASK_ENV_FILE") || return 1
  jq -n --rawfile q <(printf '%s' "$red") '{role: "user", content: $q}' > "$_ASK_TMP/new.json" &&
    _byo_append "$_ASK_TMP/new.json"
}

# Tool results (already redacted by _ask_prepare_content) in the provider's format
_byo_add_results() {
  case "$AI_DIALECT" in
    anthropic)
      jq -s '{role: "user", content: [.[] | {type: "tool_result", tool_use_id, content, is_error}]}' \
        "$_ASK_RESULTS_FILE" > "$_ASK_TMP/new.json"
      ;;
    openai)
      jq -s '[.[] | {role: "tool", tool_call_id: .tool_use_id,
                     content: (if .is_error then "ERROR: " + .content else .content end)}]' \
        "$_ASK_RESULTS_FILE" > "$_ASK_TMP/new.json"
      ;;
    ollama)
      jq -n --slurpfile t "$_BYO_TURN" '[inputs] as $r | [range(0; $r | length) as $i
          | {role: "tool", tool_name: ($t[0].tools[$i].name // ""),
             content: (if $r[$i].is_error then "ERROR: " + $r[$i].content else $r[$i].content end)}]' \
        "$_ASK_RESULTS_FILE" > "$_ASK_TMP/new.json"
      ;;
  esac
  _byo_append "$_ASK_TMP/new.json"
}

# ── One request ──

_byo_build_body() {
  local out="$1" max="$2" effort="$3" extras="false"
  case "$AI_DIALECT" in
    anthropic)
      # Newer request fields only for the real API (proxies may reject them)
      [[ "$(_ai_url_host "$AI_BASE_URL")" == "api.anthropic.com" ]] && extras="true"
      jq -n --arg model "$AI_MODEL" --argjson max "${max:-16000}" --arg effort "$effort" --argjson x "$extras" \
        --rawfile sys "$_ASK_TMP/system.txt" --slurpfile msgs "$_ASK_TMP/msgs.json" --slurpfile tools "$_ASK_TMP/tools.json" '
        {model: $model, max_tokens: $max, stream: true, system: $sys,
         tools: [$tools[0][] | if $x then . + {eager_input_streaming: true} else . end],
         messages: $msgs[0]}
        + (if $x then {cache_control: {type: "ephemeral"}} else {} end)
        + (if $effort == "" then {} else {output_config: {effort: $effort}} end)' > "$out"
      ;;
    openai)
      jq -n --arg model "$AI_MODEL" --arg max "$max" --arg p "$AI_PROVIDER" \
        --rawfile sys "$_ASK_TMP/system.txt" --slurpfile msgs "$_ASK_TMP/msgs.json" --slurpfile tools "$_ASK_TMP/tools.json" '
        {model: $model, stream: true,
         messages: ([{role: "system", content: $sys}] + $msgs[0]),
         tools: [$tools[0][] | {type: "function", function: {name, description, parameters: .input_schema}}]}
        + (if $p == "openai" then {max_completion_tokens: (($max | tonumber?) // 16000), stream_options: {include_usage: true}}
           elif $max != "" then {max_tokens: ($max | tonumber)} else {} end)' > "$out"
      ;;
    ollama)
      jq -n --arg model "$AI_MODEL" --arg max "$max" --argjson ctx "$(_ai_limit MUSTER_OLLAMA_NUM_CTX num_ctx 16384 2048 1048576)" \
        --rawfile sys "$_ASK_TMP/system.txt" --slurpfile msgs "$_ASK_TMP/msgs.json" --slurpfile tools "$_ASK_TMP/tools.json" '
        {model: $model, stream: true,
         messages: ([{role: "system", content: $sys}] + $msgs[0]),
         tools: [$tools[0][] | {type: "function", function: {name, description, parameters: .input_schema}}],
         options: ({num_ctx: $ctx} + (if $max != "" then {num_predict: ($max | tonumber)} else {} end))}' > "$out"
      ;;
  esac
}

_byo_url() {
  case "$AI_DIALECT" in
    anthropic) printf '%s/v1/messages' "$AI_BASE_URL" ;;
    openai) printf '%s/chat/completions' "$AI_BASE_URL" ;;
    ollama) printf '%s/api/chat' "$AI_BASE_URL" ;;
  esac
}

# The provider's error message from a response body, redacted and shortened
_byo_error_message() {
  local body="$1" m
  m=$(printf '%s' "$body" | jq -r '(.error.message // (.error | strings) // .message // .detail // empty) | tostring' 2>/dev/null | head -c 600)
  [[ -z "$m" ]] && m=$(printf '%s' "$body" | head -c 300)
  m=$(printf '%s' "$m" | redact_text "" 2>/dev/null) || m=""
  printf '%s' "$m" | LC_ALL=C tr -d '\000-\010\013-\037\177' | head -c 300
}

# Stream one request. 0 = turn assembled in $_BYO_TURN, 1 = fatal (reported),
# 2 = transient (nothing was kept; send the same request again).
_byo_stream() {
  local round="$1" max="$2" effort="$3"
  local hdr="$_ASK_TMP/headers" raw="$_ASK_TMP/raw" url status
  : > "$hdr"
  : > "$raw"
  : > "$_ASK_TMP/curl_err"
  _BYO_FAIL_REASON=""
  _BYO_RETRY_AFTER=""
  _byo_build_body "$_ASK_TMP/req.json" "$max" "$effort" || {
    _ask_fail "request_failed" "Couldn't build the request for ${AI_PROVIDER}"
    return 1
  }
  url=$(_byo_url)

  local rec kind rest delta ev stream_err=""
  while IFS= read -r rec; do
    kind="${rec%%$'\t'*}"
    rest="${rec#*$'\t'}"
    delta="${rest%%$'\t'*}"
    ev="${rest#*$'\t'}"
    case "$kind" in
      T)
        if [[ "$_ASK_JSON" == "true" ]]; then
          _ask_emit "$ev"
        else
          printf -v delta '%b' "$delta"
          _md_feed "$delta"
        fi
        ;;
      E) printf -v stream_err '%b' "$delta" ;;
    esac
  done < <(curl -sS -N --no-buffer --max-time "${MUSTER_AI_TIMEOUT:-600}" -D "$hdr" \
    -H @"$_ASK_TMP/ai_headers" \
    -H 'Content-Type: application/json' \
    -H "User-Agent: muster/${MUSTER_VERSION:-dev}" \
    -X POST --data-binary @"$_ASK_TMP/req.json" "$url" 2>"$_ASK_TMP/curl_err" |
    tee "$raw" | jq --unbuffered -Rr --arg d "$AI_DIALECT" "$_BYO_LIVE_JQ" 2>/dev/null)

  [[ "$_ASK_JSON" == "true" ]] || _md_break

  status=$(tr -d '\r' < "$hdr" | awk '/^HTTP\//{s=$2} END{print s}')
  [[ -z "$status" ]] && status="000"
  _BYO_RETRY_AFTER=$(tr -d '\r' < "$hdr" | awk 'tolower($1)=="retry-after:"{print $2}' | tail -1)

  local label host body msg
  label=$(_byo_provider_label "$AI_PROVIDER")
  host=$(_ai_url_host "$AI_BASE_URL")
  case "$status" in
    2??) ;;
    000)
      local cerr=""
      cerr=$(head -1 "$_ASK_TMP/curl_err" 2>/dev/null | sed 's/^curl: ([0-9]*) //')
      if grep -qiE 'Failed to connect|Could not resolve|Connection refused|Couldn.t connect' "$_ASK_TMP/curl_err" 2>/dev/null; then
        _ask_fail "provider_unreachable" "Can't reach ${label} at ${host}${cerr:+ (${cerr})}"
        if [[ "$_ASK_JSON" != "true" ]]; then
          if [[ "$AI_PROVIDER" == "ollama" ]]; then
            printf '  %bIs Ollama running? Start it with: ollama serve%b\n' "$DIM" "$RESET"
          else
            printf '  %bCheck your connection and the base URL (%s).%b\n' "$DIM" "$AI_BASE_URL" "$RESET"
          fi
        fi
        return 1
      fi
      _BYO_FAIL_REASON="dropped"
      return 2
      ;;
    408 | 409 | 425 | 429 | 500 | 502 | 503 | 504 | 529)
      _BYO_FAIL_REASON="$status"
      return 2
      ;;
    *)
      body=$(head -c 20000 "$raw")
      msg=$(_byo_error_message "$body")
      case "$status" in
        401 | 403)
          _ask_fail "provider_unauthorized" "${label} rejected the API key (HTTP ${status})${msg:+: ${msg}}"
          if [[ "$_ASK_JSON" != "true" ]]; then
            printf '  %bThe key came from %s. Fix it, or store a new one with: muster settings --global ai.api_key set%b\n' \
              "$DIM" "${AI_KEY_SOURCE:-nowhere (no key is set)}" "$RESET"
          fi
          ;;
        404)
          _ask_fail "model_not_found" "${label} doesn't know model ${AI_MODEL} or the endpoint (HTTP 404)${msg:+: ${msg}}"
          if [[ "$_ASK_JSON" != "true" ]]; then
            if [[ "$AI_PROVIDER" == "ollama" ]]; then
              printf '  %bDownload it with: ollama pull %s%b\n' "$DIM" "$AI_MODEL" "$RESET"
            else
              printf '  %bPick another with --model (or: muster settings --global ai.model <name>).%b\n' "$DIM" "$RESET"
            fi
          fi
          ;;
        *)
          _ask_fail "provider_error" "${label} refused the request (HTTP ${status})${msg:+: ${msg}}"
          ;;
      esac
      return 1
      ;;
  esac

  if ! jq -Rn --arg d "$AI_DIALECT" --arg pfx "call_${_BYO_SESSION}_${round}_" "$_BYO_ASSEMBLE_JQ" < "$raw" > "$_BYO_TURN" 2>/dev/null; then
    _BYO_FAIL_REASON="dropped"
    return 2
  fi
  local err etype complete
  err=$(jq -r '.error // empty' "$_BYO_TURN")
  etype=$(jq -r '.error_type // empty' "$_BYO_TURN")
  complete=$(jq -r '.complete' "$_BYO_TURN")
  [[ -z "$err" && -n "$stream_err" ]] && err="$stream_err"
  if [[ -n "$err" ]]; then
    case "$etype" in
      overloaded_error | api_error | rate_limit_error | server_error)
        _BYO_FAIL_REASON="$etype"
        return 2
        ;;
    esac
    err=$(printf '%s' "$err" | redact_text "" 2>/dev/null | LC_ALL=C tr -d '\000-\010\013-\037\177' | head -c 300)
    _ask_fail "provider_error" "${label} hit an error: ${err}"
    return 1
  fi
  if [[ "$complete" != "true" ]]; then
    _BYO_FAIL_REASON="dropped"
    return 2
  fi
  return 0
}

# A request with retries for transient failures (rate limits, overload,
# dropped connections). Nothing is added to the conversation until a turn
# completes, so resending is safe.
_byo_turn() {
  local round="$1" max="$2" effort="$3" attempt=0 rc delay
  while true; do
    _byo_stream "$round" "$max" "$effort"
    rc=$?
    ((rc == 2)) || return "$rc"
    attempt=$((attempt + 1))
    if ((attempt > 2)); then
      local label
      label=$(_byo_provider_label "$AI_PROVIDER")
      case "$_BYO_FAIL_REASON" in
        429 | rate_limit_error) _ask_fail "provider_rate_limited" "${label} is rate limiting this key (HTTP 429). Try again in a minute." ;;
        dropped) _ask_fail "stream_interrupted" "The connection to ${label} dropped before the answer finished. Run muster ask again to retry." ;;
        *) _ask_fail "provider_unavailable" "${label} is overloaded or unavailable (${_BYO_FAIL_REASON}). Try again shortly." ;;
      esac
      return 1
    fi
    delay=$((${MUSTER_AI_RETRY_DELAY:-3} * attempt))
    if [[ "$_BYO_RETRY_AFTER" =~ ^[0-9]+$ ]] && ((_BYO_RETRY_AFTER > delay)); then
      delay="$_BYO_RETRY_AFTER"
      ((delay > 30)) && delay=30
    fi
    if [[ "$_ASK_JSON" == "true" ]]; then
      _ask_emit "$(jq -cn --argjson n "$attempt" --arg r "$_BYO_FAIL_REASON" '{type: "retrying", attempt: $n, reason: $r}')"
    else
      printf '  %b(%s, retrying…)%b\n' "$DIM" "$([[ "$_BYO_FAIL_REASON" == "dropped" ]] && echo "Connection hiccup" || echo "Provider busy")" "$RESET"
    fi
    sleep "$delay"
    _md_reset
  done
}

# ── Main loop ──

# Usage: _ask_byo_run question context_json project_name failure
_ask_byo_run() {
  local question="$1" ctx="$2" project_name="$3" failure="$4"

  # Secrets for the provider go into a 0600 header file (curl -H @file), never argv
  : > "$_ASK_TMP/ai_headers"
  chmod 600 "$_ASK_TMP/ai_headers"
  case "$AI_DIALECT" in
    anthropic)
      printf 'x-api-key: %s\nanthropic-version: 2026-10-21\n' "$_AI_KEY" > "$_ASK_TMP/ai_headers"
      ;;
    *)
      if [[ -n "$_AI_KEY" ]]; then
        printf 'Authorization: Bearer %s\n' "$_AI_KEY" > "$_ASK_TMP/ai_headers"
      else
        printf 'Accept: */*\n' > "$_ASK_TMP/ai_headers"
      fi
      ;;
  esac
  _AI_KEY=""

  _BYO_SESSION=$(od -An -tx1 -N6 /dev/urandom 2>/dev/null | tr -d ' \n')
  [[ -z "$_BYO_SESSION" ]] && _BYO_SESSION="$$${RANDOM}"
  _BYO_TURN="$_ASK_TMP/turn.json"
  printf '[]' > "$_ASK_TMP/msgs.json"

  # Tools: the hosted set, minus the ones a remote server can't run
  local drop=""
  [[ -n "$_ASK_SERVER" ]] && drop=" $(_ask_remote_unavailable_list) "
  if ! jq --arg drop "$drop" '[.[] | .name as $n | select(($drop | contains(" " + $n + " ")) | not)]' \
    "$MUSTER_ROOT/lib/core/assistant_tools.json" > "$_ASK_TMP/tools.json" 2>/dev/null; then
    _ask_fail "install_broken" "lib/core/assistant_tools.json is missing or invalid (reinstall muster)"
    return 1
  fi
  if [[ ! -f "$MUSTER_ROOT/lib/core/assistant_prompt.md" ]]; then
    _ask_fail "install_broken" "lib/core/assistant_prompt.md is missing (reinstall muster)"
    return 1
  fi
  {
    cat "$MUSTER_ROOT/lib/core/assistant_prompt.md"
    printf '\n# This session\nProject: %s\nContext (JSON, redacted on the user'"'"'s machine):\n%s\n' "$project_name" "$ctx"
  } > "$_ASK_TMP/system.txt"

  local max_turns max_tokens effort=""
  max_turns=$(_ai_limit MUSTER_AI_MAX_TURNS max_turns "$_ASK_MAX_ROUNDS" 1 100)
  max_tokens="${MUSTER_AI_MAX_TOKENS:-$(_ai_setting max_tokens)}"
  [[ "$max_tokens" =~ ^[0-9]+$ ]] || max_tokens=""
  if [[ -n "$max_tokens" ]]; then
    ((max_tokens < 256)) && max_tokens=256
    ((max_tokens > 128000)) && max_tokens=128000
  elif [[ "$AI_DIALECT" == "anthropic" ]]; then
    max_tokens=16000
  fi
  if [[ "$AI_DIALECT" == "anthropic" ]]; then
    effort="${MUSTER_AI_EFFORT:-$(_ai_setting effort)}"
    case "$effort" in low | medium | high | xhigh | max) ;; *) effort="" ;; esac
  fi
  local max_ctx
  max_ctx=$(_ai_limit MUSTER_AI_MAX_CONTEXT max_context 600000 20000 20000000)

  local host local_ep=false
  host=$(_ai_url_host "$AI_BASE_URL")
  _ai_url_is_local "$AI_BASE_URL" && local_ep=true
  if [[ "$_ASK_JSON" == "true" ]]; then
    _ask_emit "$(jq -cn --arg s "byo_${_BYO_SESSION}" --arg p "$AI_PROVIDER" --arg m "$AI_MODEL" --arg h "$host" \
      --argjson l "$local_ep" --arg srv "$_ASK_SERVER" --arg t "$_ASK_SERVER_TRANSPORT" \
      '{type: "session", session_id: $s, plan: "byo", provider: $p, model: $m, endpoint: $h, local: $l}
       + (if $srv == "" then {} else {server: $srv, transport: $t} end)')"
  else
    echo ""
    printf '  %bMuster Assistant%b  %byour own AI · %s · %s%b\n' "${BOLD}${ACCENT_BRIGHT}" "$RESET" "$DIM" "$AI_PROVIDER" "$AI_MODEL" "$RESET"
    if [[ "$local_ep" == "true" ]]; then
      printf '  %bRuns on this machine (%s) · nothing leaves it%b\n' "$DIM" "$host" "$RESET"
    else
      printf '  %bSends redacted data to %s%b\n' "$DIM" "$(_byo_dest_label)" "$RESET"
    fi
    if [[ -n "$_ASK_SERVER" ]]; then
      printf '  %bServer %s (%s) · tools run on that server%b\n' "$DIM" "$_ASK_SERVER" "$_ASK_SERVER_TRANSPORT" "$RESET"
    fi
    if [[ -n "$failure" && -z "${MUSTER_ASK_FAILURE_SERVICE:-}" ]]; then
      printf '  %bIncluding the last failed deploy (%s) as context%b\n' "$DIM" "${failure%%|*}" "$RESET"
    fi
    echo ""
  fi

  local rc=0 rounds round=0 ntools i t id name input bad kind summary ev stop
  while true; do
    if ! _byo_add_user "$question"; then
      _ask_fail "redaction_failed" "Couldn't redact the question; nothing was sent"
      rc=1
      break
    fi
    rounds=0
    while true; do
      if (($(wc -c < "$_ASK_TMP/msgs.json") > max_ctx)); then
        _ask_fail "conversation_too_long" "This conversation is too long for one session. Start a new muster ask with a narrower question."
        rc=1
        break 2
      fi
      round=$((round + 1))
      _md_reset
      if ! _byo_turn "$round" "$max_tokens" "$effort"; then
        rc=1
        break 2
      fi
      stop=$(jq -r '.stop' "$_BYO_TURN")
      [[ "$_ASK_JSON" == "true" ]] &&
        _ask_emit "$(jq -c '{type: "turn_end", stop_reason: .stop, usage}' "$_BYO_TURN")"
      # Keep the assistant turn (unchanged) unless it is empty
      if jq -e '.hist | (.content | if type == "array" then length > 0 else (. // "") != "" end) or ((.tool_calls // []) | length > 0)' "$_BYO_TURN" >/dev/null 2>&1; then
        jq '.hist' "$_BYO_TURN" > "$_ASK_TMP/new.json" && _byo_append "$_ASK_TMP/new.json"
      fi
      ntools=$(jq '.tools | length' "$_BYO_TURN")
      if ((ntools == 0)); then
        if [[ "$_ASK_JSON" != "true" ]]; then
          case "$stop" in
            max_tokens) printf '  %b(The answer was cut off.)%b\n' "$DIM" "$RESET" ;;
            refusal) printf '  %b(The model declined to answer.)%b\n' "$DIM" "$RESET" ;;
          esac
        fi
        break
      fi
      rounds=$((rounds + 1))
      if ((rounds > max_turns)); then
        _ask_fail "too_many_tool_rounds" "Stopped after ${max_turns} tool rounds."
        rc=1
        break 2
      fi
      : > "$_ASK_RESULTS_FILE"
      i=0
      while ((i < ntools)); do
        t=$(jq -c --argjson i "$i" '.tools[$i]' "$_BYO_TURN")
        id=$(printf '%s' "$t" | jq -r '.id // ""')
        name=$(printf '%s' "$t" | jq -r '.name // ""')
        input=$(printf '%s' "$t" | jq -c '.input // {}')
        bad=$(printf '%s' "$t" | jq -r '.bad // false')
        kind=$(_ask_kind "$name" "$input")
        summary=$(_byo_summary "$name" "$input")
        [[ -z "$summary" ]] && summary="$name"
        ev=$(jq -cn --arg id "$id" --arg n "$name" --argjson in "$input" --arg k "$kind" --arg s "$summary" \
          '{type: "tool_request", tool_use_id: $id, name: $n, input: $in, kind: $k, summary: $s}')
        [[ "$_ASK_JSON" == "true" ]] && _ask_emit "$ev"
        if [[ "$bad" == "true" ]]; then
          [[ "$_ASK_JSON" == "true" ]] || printf '  %b! Refused %s: incomplete tool input%b\n' "$YELLOW" "$name" "$RESET"
          _ask_add_result "$id" "Tool input was not valid JSON (it may have been cut off by the output token limit). Call the tool again with complete input." true "$name"
        else
          _ask_run_tool "$ev"
        fi
        i=$((i + 1))
      done
      [[ "$_ASK_JSON" == "true" ]] || echo ""
      _byo_add_results
    done

    # Follow-ups
    question=""
    if [[ "$_ASK_JSON" == "true" ]]; then
      _ask_emit '{"type":"awaiting_input"}'
      local line
      while IFS= read -r line; do
        question=$(printf '%s' "$line" | jq -r '.message // empty' 2>/dev/null)
        [[ -n "$question" ]] && break
        [[ "$(printf '%s' "$line" | jq -r '.end // false' 2>/dev/null)" == "true" ]] && break
      done
    elif [[ "$_ASK_TTY" == "true" ]]; then
      printf '\n  %bAsk a follow-up, or press Enter to finish%b\n  %b›%b ' "$DIM" "$RESET" "$ACCENT" "$RESET"
      IFS= read -r question || question=""
      echo ""
    fi
    [[ -z "$question" ]] && break
  done

  [[ "$_ASK_JSON" == "true" ]] && _ask_emit "$(jq -cn --arg s "byo_${_BYO_SESSION}" --argjson ok "$([[ $rc -eq 0 ]] && echo true || echo false)" '{type: "done", session_id: $s, ok: $ok}')"
  return "$rc"
}
