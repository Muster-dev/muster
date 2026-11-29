# Muster Assistant (`muster ask`) and `muster cloud connect`

The Muster Assistant is a paid Fleet Cloud feature that helps with troubleshooting. Ask it why a deploy failed and it reads your status, logs, history and hooks on this machine. It explains what went wrong, and it can propose fixes (rollback, redeploy, restart, a hook edit) that run only after you approve each one.

The protocol is in [assistant-and-pairing.md](assistant-and-pairing.md). The server runs the model and keeps the conversation. Tools run locally, inside muster, and only their redacted results leave the machine.

Don't want the hosted service? Use your own AI provider instead (Anthropic, OpenAI, Ollama, or any OpenAI-compatible API): [Bring your own AI](#bring-your-own-ai---provider). It needs no Fleet Cloud account, and with Ollama it works fully offline.

## Quick start

```bash
muster cloud login                 # once per machine
cd my-project
muster ask "why did api fail?"     # or just `muster ask` after a failed deploy
```

The first time you use it in a project, muster asks:

```
Send redacted logs and config from shop to the Muster Assistant? [y/N]
```

Your answer is stored in `.muster/assistant.json`. That file is per person and per machine, and muster adds it to `.gitignore`. In CI, pass `--yes` to give consent.

## Asking about a fleet server (`--server`)

```bash
muster ask --server byricky "why is web slow?"     # from any directory
```

`--server <name>` asks about a server in your fleet config (`muster fleet list`) instead of a local project. It works outside any project. The server must be in **muster mode** (muster installed there), over Fleet Cloud (`--transport cloud`) or SSH. Push-mode servers are refused.

- Before a session is started, muster fetches `muster status --json` from the server. If the server can't be reached, you get `Couldn't get status from <server>` and no assistant session is used.
- Consent is per server, asked once: `Send redacted status, logs and history from server <name> to the Muster Assistant? [y/N]`. It is stored in `~/.muster/assistant/servers.json` (mode 0600). `--yes` gives it without a prompt. The global kill switch (`assistant off`) applies too.
- The session context says the session is remote (`surface: "cli"`, `remote: {server, transport, mode, muster_version, unavailable_tools}`, and a note that every tool runs on that server). The services list comes from the server.
- Every result still goes through `redact_text` before it is sent. The server's `.env` isn't on this computer, so its literal values can't be masked, but the pattern rules still apply.

| Tool | Runs on the server |
|------|--------------------|
| `muster_status` | `muster status --json` (through the cloud relay, or SSH with the paired token) |
| `muster_logs` | `muster fleet logs <server> <svc> --tail N` |
| `muster_history` | `muster history --json [svc]` (the same as `muster fleet history <server> --json`) |
| `muster_hooks_status` | `muster hooks status --json` |
| `muster_diagnose` | status of the service, its last failed history event, and an 80-line log tail, combined (there's no remote diagnose command) |
| `muster_deploy {dry_run: true}` | `muster deploy [svcs] --dry-run` (read) |
| `muster_deploy` | `muster deploy [svcs]`, after approval |
| `muster_rollback` | `muster rollback <svc>`, after approval |
| `muster_restart` | `muster fleet restart <server> <svc> --yes`, after approval |
| `read_config`, `read_hook`, `muster_doctor`, `propose_hook_edit` | Not available. The tool result is an error: "not available for remote servers yet — run muster ask inside the project on that server". A hook edit is refused before any approval prompt. |

Approvals work the same as local mode: the prompt is `Run this on <server>? [y/N]`, or pass `--allow-actions` without a terminal, or send `{"approve": id}` in `--json` mode. Hooks must already be approved on the server itself (`muster hooks approve` there). muster never passes `--yes` to a remote deploy or rollback.

## Bring your own AI (`--provider`)

`muster ask --provider <p>` runs the same assistant against your own AI provider. It uses the same tools, input validation, approvals, redaction, `--server` mode and `--json` events as the hosted service. The difference is where the agent loop runs: on your machine, between muster and your provider. There's no Fleet Cloud login and no session allowance. You pay your provider directly.

| Provider | API used | Key | Default model |
|----------|----------|-----|---------------|
| `anthropic` | Messages API, streaming (`POST https://api.anthropic.com/v1/messages`, `anthropic-version: 2026-10-21`) | `ANTHROPIC_API_KEY` | `claude-opus-5-5` |
| `openai` | Chat Completions, streaming (`POST https://api.openai.com/v1/chat/completions`) | `OPENAI_API_KEY` | `gpt-5` |
| `openai-compatible` | Chat Completions at `--base-url` (OpenRouter, LM Studio, vLLM, Groq, Together, llama.cpp server…) | `MUSTER_AI_API_KEY` (optional) | none, `--model` is required |
| `ollama` | Native chat API, streaming NDJSON (`POST http://localhost:11434/api/chat`) | none | `llama3.1` |

The OpenAI-style providers use Chat Completions rather than the Responses API. It's the one format that OpenAI, every OpenAI-compatible server and the same streaming parser all share. Ollama uses its native API so muster can raise the context window (`num_ctx`, default 16384; set `MUSTER_OLLAMA_NUM_CTX`). Ollama's default window is too small for the system prompt plus the tool definitions.

### Examples

```bash
# Anthropic
export ANTHROPIC_API_KEY=…                       # or store it (below)
muster ask --provider anthropic "why did api fail?"
muster ask --provider anthropic --model claude-sonnet-5-5

# OpenAI
export OPENAI_API_KEY=…
muster ask --provider openai --model gpt-5-mini "why is web unhealthy?"

# Ollama: local, works with no network at all
ollama pull qwen3                                # pick a model that supports tools
muster ask --provider ollama --model qwen3 "why did api fail?"

# Any OpenAI-compatible API
export MUSTER_AI_API_KEY=…
muster ask --provider openai-compatible --base-url https://openrouter.ai/api/v1 --model anthropic/claude-sonnet-5.5
muster ask --provider openai-compatible --base-url http://localhost:1234/v1 --model qwen2.5-coder   # LM Studio, no key
muster ask --provider openai-compatible --base-url https://api.groq.com/openai/v1 --model llama-3.3-70b-versatile

# A fleet server, with your own AI
muster ask --server prod-1 --provider anthropic "why is web slow?"
```

### Make it the default

```bash
muster settings --global ai.provider anthropic     # plain `muster ask` now uses it
muster settings --global ai.model claude-sonnet-5-5
muster settings --global ai.base_url https://…     # openai-compatible / remote ollama
muster settings --global ai.api_key set            # prompts without echo; or: printf %s "$KEY" | muster settings --global ai.api_key set
muster settings --global ai.api_key                # "set for anthropic (keychain)" / "not set"
muster settings --global ai.api_key off            # remove the stored key
muster settings --global ai.provider off           # back to the hosted assistant
```

`--provider muster` uses the hosted assistant for one run even when `ai.provider` is set. `ai.model` and `ai.base_url` apply only to the provider named in `ai.provider`. The environment variables `MUSTER_AI_PROVIDER`, `MUSTER_AI_MODEL` and `MUSTER_AI_BASE_URL` override the settings. When `ai.provider` is set, the deploy failure menu offers **Explain with AI** without a Fleet Cloud login.

### Keys

muster looks for a key in this order: `MUSTER_AI_API_KEY`, then the provider's own variable (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`), then the stored key. `ai.api_key set` stores it in the system keychain (macOS Keychain, or `secret-tool` on Linux). On a machine without a keychain it goes in `~/.muster/tokens/ai.json` (mode 0600); set `MUSTER_AI_NO_KEYCHAIN=1` (or `MUSTER_CLOUD_NO_KEYCHAIN=1`) to use that file even when a keychain exists. It is never written to `settings.json`, never passed on a command line (it reaches `curl` through a 0600 header file, and reaches the keychain on stdin), and never printed or logged. muster refuses to send a key over plain `http://` to anything other than localhost.

### Privacy

- **Your data goes to the provider you chose**, and to no one else. Muster's servers aren't involved. The banner says where it goes: `Sends redacted data to Anthropic (api.anthropic.com)`, or `Runs on this machine (localhost:11434) · nothing leaves it` for a local endpoint.
- The same redaction as the hosted mode runs on everything before it is sent: the session context, every tool result, and your question too. It fails closed. Provider error messages are redacted before they're shown.
- Consent is separate for each provider. Saying yes to the hosted assistant doesn't cover OpenAI, and saying yes to OpenAI doesn't cover Anthropic. It's stored in `.muster/assistant.json` under `providers` (or in `~/.muster/assistant/servers.json` for `--server`). `--yes` gives it without a prompt. `assistant off` turns BYO mode off too.
- The provider's own data retention and training policies apply. Check them, or use Ollama to keep everything local.

### How it works

The system prompt is open source: [`lib/core/assistant_prompt.md`](../lib/core/assistant_prompt.md). It covers muster concepts, a troubleshooting method, approval rules and redaction rules, and it is independent of the hosted service's prompt. The tool schemas are in [`lib/core/assistant_tools.json`](../lib/core/assistant_tools.json). The project context (stack, services, the last failure, all redacted) is appended to the prompt. The model only proposes tool calls. muster validates each one, decides read vs action itself, writes the approval summary itself (`Roll back api to the previous version`, never text from the model) and runs it. With `--server`, the tools that can't run remotely aren't offered to the model at all.

| Limit | Default | Change it |
|-------|---------|-----------|
| Tool rounds per question | 25 | `MUSTER_AI_MAX_TURNS` / `ai.max_turns` (1–100) |
| Output tokens per response | 16000 (Anthropic, OpenAI); the server's default otherwise | `MUSTER_AI_MAX_TOKENS` / `ai.max_tokens` |
| Effort (Anthropic only) | the model's default | `MUSTER_AI_EFFORT` / `ai.effort` (`low` … `max`) |
| Request timeout | 600 s | `MUSTER_AI_TIMEOUT` |
| Conversation size | 600 KB | `MUSTER_AI_MAX_CONTEXT` |
| Characters per tool result | 30000 (the tail is kept) | (same as hosted) |

Errors: `401/403` → `<Provider> rejected the API key` plus where the key came from (`provider_unauthorized`). `404` → `model_not_found` (Ollama adds `ollama pull <model>`). Other `4xx` → `provider_error`, with the provider's message. `429`, `5xx`, `529`, overloaded streams and dropped connections are retried twice with backoff (`Retry-After` is honoured, up to 30 s), then reported as `provider_rate_limited` / `provider_unavailable` / `stream_interrupted`. An unreachable endpoint → `provider_unreachable` (Ollama adds `Is Ollama running? Start it with: ollama serve`). Ctrl+C stops the stream and exits 130.

### Limits by provider

- **anthropic**: thinking blocks are passed back unchanged, signatures included. Fallback models and server-side tools aren't used. For the real API (`api.anthropic.com`), requests also turn on prompt caching and streamed tool input. For other base URLs (proxies), those fields are left out.
- **openai**: Chat Completions only, so reasoning summaries aren't shown. `max_completion_tokens` is sent. `temperature` isn't.
- **openai-compatible**: tool calling depends on the server and the model. Models without tool support answer from the context alone and never call a tool. Usage numbers are reported only if the server sends them.
- **ollama**: pick a model with tool support (`qwen3`, `llama3.1`, `mistral-nemo`…). Small models make more invalid tool calls; muster refuses those with an error result, as in hosted mode. Thinking output isn't shown.

## A session

```
$ muster ask "why did api fail?"

  Muster Assistant  free plan  · 4 sessions left
  Including the last failed deploy (api) as context

  Let me check the current status first.
  Checking service status…
  Reading api logs…

  The api deploy failed: the database password is wrong.

  ▸ Roll back api to the previous version
  ? Run this? [y/N] y
  Running…
  * Done

  Summary
  • Rolled back api
  • Fix DB_PASSWORD in .env, then redeploy

  Ask a follow-up, or press Enter to finish
  ›
```

- **Read tools** run right away. A dim line shows each one ("Reading api logs…").
- **Action tools** show a summary and ask `Run this? [y/N]`. Without a terminal they are declined, unless you pass `--allow-actions`. A declined action is reported back to the model as `"The user declined this action."`, so it can suggest something else.
- **Hook edits** (`propose_hook_edit`) show a colored unified diff. The edit is written only if you approve it, and that same approval re-approves the hook on this machine (`muster hooks approve <svc>`). If the service has other unreviewed hook changes, muster doesn't approve them for you: it writes the edit and asks you to run `muster hooks approve` yourself.

### Tools

| Tool | Kind | Runs |
|------|------|------|
| `muster_status` | read | `muster status --json` |
| `muster_logs {service, lines≤500}` | read | `muster logs <svc> --tail N`. Before the engine JSON API lands, it falls back to the newest deploy log for the service |
| `muster_history {service?, limit?}` | read | `muster history --json` |
| `muster_doctor` | read | `muster doctor --json` |
| `muster_diagnose {service}` | read | last failed event, deploy log tail, and k8s diagnosis (k8s services) |
| `muster_hooks_status` | read | `muster hooks status --json`. Falls back to `muster hooks verify` |
| `read_config` | read | `muster.json`, with credentials sections removed and env values masked |
| `read_hook {service, hook}` | read | the hook file |
| `muster_deploy {services?, dry_run?}` | action (read when `dry_run`) | `muster deploy [svcs] [--dry-run]` |
| `muster_rollback {service}` | action | `muster rollback <svc>` (`--json` when supported) |
| `muster_restart {service}` | action | `muster restart <svc>`. Returns an error on muster versions without `restart` |
| `propose_hook_edit {service, hook, new_content, reason}` | action | diff, then write and approve |

The client decides read vs action from its own table, not from the server's `kind` field. It rejects unknown tools, services that aren't in `muster.json`, unknown hook names, and string inputs containing shell metacharacters. Tools that need the local JSON API use a local API token, `muster-assistant` (deploy scope). It is created the first time it's needed and stored at `~/.muster/assistant/local-token` (mode 0600).

## Privacy and redaction

Before anything is sent, muster runs `lib/core/redact.sh` on every tool result and on the session context. It replaces the following with `‹redacted›`:

- values of secret-looking keys (`password`, `secret`, `token`, `api_key`, `private_key`, `credential`, `auth`…) in `KEY=VALUE`, JSON, YAML and HTTP headers
- bearer and basic credentials
- `mst_*` tokens, AWS access keys, GitHub tokens, Slack tokens and webhooks, Discord webhooks, JWTs and Stripe-style keys
- PEM blocks
- passwords in URLs (`postgres://user:‹redacted›@host`)
- any value from the project's `.env` that is 6 or more characters long and not a plain number or a common word

Redaction fails closed: if `jq` is missing, nothing is sent. Your Fleet Cloud token goes only in the `Authorization` header. It is never placed on a command line or in a request body.

Turn the assistant off on a machine:

```bash
muster settings --global assistant off   # on to re-enable
```

## Flags

| Flag | Effect |
|------|--------|
| `--provider <p>` | Your own AI: `anthropic`, `openai`, `openai-compatible`, `ollama` (`muster` = hosted). Default: `ai.provider` |
| `--model <name>` | Model for `--provider` |
| `--base-url <url>` | API base URL (required for `openai-compatible`) |
| `--server <name>` | Ask about a fleet server instead of a local project (above) |
| `--yes`, `-y` | Consent for this project (or `--server`) without a prompt |
| `--allow-actions` | Without a terminal, approve action tools automatically |
| `--read-only` | Decline every action tool (used by the deploy failure menu) |
| `--json` | NDJSON on stdout, for muster-tui (below) |

## Errors

| Situation | What you see |
|-----------|--------------|
| Not logged in, or token revoked (401/403) | `Sign in with: muster cloud login` |
| Out of sessions (402) | `Upgrade to keep going: <upgrade_url>` |
| Network problem | `Can't reach the Muster Assistant at …` |
| `--server` with a bad or unknown name | `Invalid server name` / `No server named '…' in the fleet` (`invalid_server` / `unknown_server`) |
| `--server` push-mode server, no fleet, no muster-tunnel | `push_mode` / `no_fleet` / `no_tunnel` |
| `--server` unreachable | `Couldn't get status from <server>: …` (`server_unreachable`), no session used |
| Stream cut off | `The connection dropped before the answer finished.` |
| This muster is too old for Fleet Cloud (426 / 403 `client_unsupported`) | `This version of muster is too old for Fleet Cloud — run muster update` (`client_outdated` / `client_unsupported`, with `min_version`) |
| Ctrl+C | `Cancelled.`, exit 130 |

Override the server with `MUSTER_ASSIST_URL` (or the global setting `cloud.assist_url`). The default is `https://cloud.getmuster.dev`.

## Deploy integration

- When an interactive deploy fails, the recovery menu gains an **Explain with AI** option, shown only if you're logged in to Fleet Cloud (or have set `ai.provider`) and the assistant is not turned off. It runs `muster ask --read-only` with the failed service, exit code and log as context, then returns to the same menu so you can Retry or Roll back.
- When a deploy fails without a terminal, muster prints `Get help: muster ask`.
- Run `muster ask` with no question after a failed deploy and it asks "Why did the <svc> deploy fail, and how do I fix it?", using the last failed deploy as context.

## `--json` mode (muster-tui)

Every stdout line is a JSON object.

- **Server events are passed through unchanged:** `text`, `thinking_summary`, `tool_request`, `turn_end`, `error`.
- **Local events:**
  - `{"type":"session","session_id","plan","remaining_sessions","server"?,"transport"?}` (`server`/`transport` only with `--server`)
  - With `--provider`, muster emits `text`, `tool_request` (with `kind` and `summary` decided by the client), `turn_end` (`stop_reason`, `usage`) and `error` itself, in the same shapes. The session event is `{"type":"session","session_id":"byo_…","plan":"byo","provider","model","endpoint","local"}`, with no `remaining_sessions`.
  - `{"type":"tool_running","tool_use_id","name","kind","summary"}`
  - `{"type":"approval_needed","tool_use_id","name","summary","input","diff"?,"server"?}` (`diff` is included for hook edits; `server` with `--server`, where the action will run)
  - `{"type":"tool_result","tool_use_id","name","is_error","content"}`: the redacted content as sent to the server
  - `{"type":"retrying","attempt","reason"?}`: a dropped connection, rate limit or busy server; the same turn is resent (up to 2 times). Text streamed before the retry may repeat.
  - `{"type":"awaiting_input"}`: the answer is finished
  - `{"type":"done","session_id","ok"}`
  - `{"type":"cancelled"}`
  - `{"type":"error","error":"payment_required"|"unauthorized"|"network_error"|…,"message","upgrade_url"?}`
- **Stdin**, one JSON object per line:
  - `{"approve":"<tool_use_id>"}` or `{"decline":"<tool_use_id>"}` answers an `approval_needed`. Answers may arrive early, and EOF declines.
  - `{"message":"…"}` after `awaiting_input` sends a follow-up. `{"end":true}` or EOF finishes the session.

## `muster cloud connect`

Run this on a server to pair it with your Fleet Cloud org. You don't need to copy any tokens.

```bash
muster cloud connect                          # interactive
muster cloud connect --name prod-1 --project /opt/shop --service --yes
```

1. It installs muster-agent if it's missing, or updates it if it's too old to pair (older than v0.4.0). The installer is `curl -fsSL https://getmuster.dev/fleet-cloud/install.sh | bash -s -- --agent --yes`. On a TTY it asks first; without one, pass `--yes`.
2. It picks the project directory: `--project`, or the current directory if it has a `muster.json`. Otherwise it asks on a TTY, or pairs with no project.
3. It runs `muster-agent pair [--name] [--project] [--relay]`. The agent prints a short code and a QR code. Approve at `cloud.getmuster.dev/pair`, for example by scanning the QR with your phone.
4. It offers to install the agent as a background service: `sudo muster-agent install-service` (systemd or launchd), or `--user-service` for a per-user service without sudo. Use `--no-service` to skip it. Without systemd or launchd (containers, minimal VMs), or when the service install fails, it starts `muster-agent run` in the background instead (`nohup`, PID in `~/.muster/muster-agent.pid`, log in `~/.muster/muster-agent.log`) and says how to keep it running across reboots. Without a TTY, `--yes` on a server with no systemd or launchd starts the agent in the background the same way (with a service manager it still installs nothing unless you pass `--service`).
   - **Kubernetes:** systemd starts the agent with an empty environment, so Fleet Cloud logs, status and deploys can't find your kubeconfig (on k3s, kubectl then falls back to the root-only `/etc/rancher/k3s/k3s.yaml` and gets `permission denied`). When the project sets `k8s.kubeconfig`, or your shell has `KUBECONFIG`, `cloud connect` offers to write a systemd drop-in, `/etc/systemd/system/muster-agent.service.d/kubeconfig.conf` (`~/.config/systemd/user/…` for `--user-service`), and restarts the agent. `--yes` agrees without asking. Otherwise it prints the file to create:

     ```ini
     [Service]
     Environment="KUBECONFIG=/home/deploy/.kube/config"
     ```

     then `sudo systemctl daemon-reload && sudo systemctl restart muster-agent`. The path must be absolute and readable by the agent's user.
5. It checks the connection with `muster-agent status --connected` (up to 15 seconds when it started the agent) and only says the server shows up under Servers once the agent is connected; otherwise it says the server is offline and how to start the agent.

`muster cloud login --qr` also prints a QR code of the login URL when `qrencode` is installed. `qrencode` is optional: without it, muster skips the QR.
