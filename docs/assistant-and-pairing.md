# Muster Assistant — protocol contract (v1)

Paid AI assistant for troubleshooting and actions. Server: `https://cloud.getmuster.dev/api/assist/*` (the Fleet Cloud dashboard, Next.js + TypeScript, Clerk for web users). Model: `claude-opus-5-5` via the official `@anthropic-ai/sdk`, adaptive thinking, streaming. The server owns the agent loop state and the conversation history; tools execute on the user's machine (muster CLI / muster-tui) and results are sent back. The Anthropic API key exists only on the server.

## Auth
- CLI / TUI: `Authorization: Bearer mst_cli_…` (the token from `muster cloud login`). The server validates it by calling the relay admin API `POST /api/v1/tokens/introspect {"token": "mst_cli_…"}` → `200 {"active": true, "token_id", "org_id", "name"}` or `200 {"active": false}` (relay ≥ 0.3.3, admin-auth, never logs the token).
- Web: Clerk session; org_id = `org_<clerkUserId>`.

## Official client identification (`X-Muster-Client`)
Every HTTP request the official muster CLI makes to Fleet Cloud (assistant endpoints `/api/assist/*`, device login `/api/v1/device/code` and `/api/v1/device/token`, and the relay health check used by `muster cloud status`) sends:

```
X-Muster-Client: muster-cli/<MUSTER_VERSION> (<os>; bash <major>.<minor>)[ <MUSTER_CLIENT_UI>]
```

- `<MUSTER_VERSION>`: the CLI version (`0.7.3`; `dev` for an unversioned checkout).
- `<os>`: `macos`, `linux`, or the lowercase `uname -s` otherwise.
- `bash <major>.<minor>`: from `BASH_VERSINFO`, for example `bash 3.2` or `bash 5.2`.
- `MUSTER_CLIENT_UI`: muster-tui sets this environment variable (for example `muster-tui/0.4.1`) when it spawns muster. If it's set, it is appended after one space. The client keeps only `[A-Za-z0-9._/+-]` and at most 80 characters, so the value can't inject header lines.
- Examples: `muster-cli/0.7.3 (macos; bash 3.2)`, `muster-cli/0.8.0 (linux; bash 5.2) muster-tui/0.4.1`.
- The `User-Agent: muster/<version>` header is still sent too.
- The header identifies the client. It is not authentication: anyone can copy it.

The server may require the header and refuse clients that are unknown or too old:
- `426 Upgrade Required` with `{"error":"client_outdated","min_version":"x.y.z"}`: the CLI is older than `min_version`.
- `403` with `{"error":"client_unsupported"}`: the client is unknown or blocked.

In either case the CLI prints `This version of muster is too old for Fleet Cloud — run muster update` (plus `Fleet Cloud needs muster x.y.z or newer` when `min_version` is given) and exits 1. With `muster ask --json` it emits `{"type":"error","error":"client_outdated"|"client_unsupported","message","client_version","min_version"?}`. `muster cloud status --json` reports `"client_outdated": true` when the relay's health check answers 426. Requests to third-party AI providers (`muster ask --provider`) never carry this header.

## Billing / entitlement
- Per org: plan `free` (5 lifetime trial sessions) or `pro` (Stripe subscription; monthly session allowance, configurable, default 100; overage metered or blocked per config).
- A "session" = one conversation (`POST /api/assist/sessions`). Token usage is recorded per turn (input, output, cache read/write) for the usage meter.
- When not entitled: `402 {"error":"payment_required","upgrade_url":"https://cloud.getmuster.dev/billing"}`.

## Endpoints
`POST /api/assist/sessions` body `{"project": "acme-store", "context": {...}}` → `201 {"session_id","plan","remaining_sessions"}`.
  `context` (all optional, already redacted by the client): `{muster_version, os, stack, services:[...], failure: {service, exit_code, log_tail:[...], diagnosis:{...}}}`.
  Remote sessions (`muster ask --server <name>`) send instead `{muster_version, os, surface: "cli", services:[...], remote: {server, transport: "cloud"|"ssh", mode: "muster", muster_version, unavailable_tools:[...]}, note}` — `project` is the server's project name (or the server name). The tools are the same; they run on that server, and `unavailable_tools` (`read_config`, `read_hook`, `muster_doctor`, `propose_hook_edit`, plus `muster_promote` and `muster_abort` on Fleet Cloud servers) return an error result.

`POST /api/assist/sessions/{id}/turns` (streams `text/event-stream`) body is ONE of:
  - `{"message": "why did api fail?"}` — a user message
  - `{"tool_results": [{"tool_use_id","content": "<string, redacted>","is_error": false}]}` — results for ALL tool calls of the previous turn
  - `{"approval": {"tool_use_id", "approved": true|false}}` is not separate: a declined action is sent as a tool_result with `is_error: true` and content `"The user declined this action."`

  SSE events (each `data:` is JSON, one event per line pair):
  - `{"type":"text","delta":"…"}` — streamed assistant text
  - `{"type":"thinking_summary","delta":"…"}` — optional short progress notes
  - `{"type":"tool_request","tool_use_id","name","input":{…},"kind":"read"|"action","summary":"Roll back api to the previous version"}` — the client must execute (read: immediately; action: only after the user approves) and reply with tool_results
  - `{"type":"turn_end","stop_reason":"end_turn"|"tool_use"|"max_tokens"|"refusal","usage":{"input_tokens","output_tokens","cache_read_input_tokens"}}`
  - `{"type":"error","error":"…"}`

`GET /api/assist/sessions/{id}` → transcript (for the dashboard panel). `GET /api/assist/usage` → plan, allowance, used, period end.

## Tools (defined server-side, executed client-side)
read (auto-run, no approval):
- `muster_status` {} → output of `muster status --json`
- `muster_logs` {service, lines (≤500)} → `muster logs <svc> --tail N` (redacted)
- `muster_history` {service?, limit?} → `muster history --json`
- `muster_doctor` {} → `muster doctor --json`
- `muster_diagnose` {service} → k8s/failure diagnosis JSON for the last failed deploy
- `muster_hooks_status` {} → `muster hooks status --json`
- `read_config` {} → muster.json (credentials sections and env values stripped)
- `read_hook` {service, hook: deploy|health|rollback|logs|cleanup} → hook file contents (redacted)
- `muster_rollout_status` {service?} → `muster rollout status [svc] --json` (muster 0.8+): versions, replicas, traffic share, rollout state/step/next gate/last analysis
action (always require explicit user approval in the client; the server never assumes approval):
- `muster_deploy` {services?: [...], dry_run?: bool}  (dry_run=true is classified read)
- `muster_rollback` {service}
- `muster_restart` {service}
- `muster_promote` {service, to?: integer 1-100, full?: boolean} → `muster promote <svc> --json [--to N | --full]` (NDJSON rollout events + final `done`). `to` and `full` are mutually exclusive; neither = the next step.
- `muster_abort` {service} → `muster abort <svc> --json` (100% traffic back to stable)
- `propose_hook_edit` {service, hook, new_content, reason} → client shows a unified diff; applies only on approval; then the hook needs `muster hooks approve` as usual (client does this only with the same approval)

Clients must reject unknown tools, and must re-validate every input (service names must exist in muster.json; no shell metacharacters).

### Rollout tools — schemas for the hosted tool definitions (dashboard `tools.ts`)

The CLI client (muster 0.8, `lib/commands/ask.sh`) implements exactly these. The client decides read vs action itself: `muster_rollout_status` always runs as read; `muster_promote` and `muster_abort` always need approval, whatever `kind` the server sends.

```json
[
  {"name": "muster_rollout_status",
   "description": "Rollout state of one or every service: versions, images, replicas, traffic share, and for a blue-green/canary rollout its state (progressing, paused, awaiting_promotion, degraded), step, next gate and last analysis.",
   "input_schema": {"type": "object", "additionalProperties": false,
     "properties": {"service": {"type": "string", "description": "Service key (default: all services)"}}}},
  {"name": "muster_promote",
   "description": "Continue a paused blue-green or canary rollout: next canary step, a given weight (to), or 100% (full); or switch blue-green traffic. Shifts production traffic; always needs the user's approval.",
   "input_schema": {"type": "object", "additionalProperties": false, "required": ["service"],
     "properties": {"service": {"type": "string"},
                    "to": {"type": "integer", "minimum": 1, "maximum": 100, "description": "Canary: go to this weight and pause"},
                    "full": {"type": "boolean", "description": "Go straight to 100%"}}}},
  {"name": "muster_abort",
   "description": "Abort a blue-green or canary rollout: 100% of traffic back to the stable version, candidate scaled to 0. Always needs the user's approval.",
   "input_schema": {"type": "object", "additionalProperties": false, "required": ["service"],
     "properties": {"service": {"type": "string"}}}}
]
```

Client-side validation: `service` must exist (for `muster_rollout_status` it may be omitted); `to` must be a whole number 1–100 (a digits-only string is accepted and converted); `to` together with `full: true` is refused; any string with shell metacharacters is refused. Rejections come back as `is_error: true` results with the reason. Results are the redacted command output (JSON document for status, NDJSON lines for promote/abort; a failure such as `{"error":"no_rollout"}` or `not_kubernetes` is an `is_error: true` result).

Remote sessions (`--server`):
- SSH muster-mode servers: all three run there (`muster rollout status|promote|abort … --json` with the paired token), promote/abort after approval.
- Fleet Cloud servers: the agent's default allowlist (`muster deploy|status|rollback|logs`) has no `rollout`/`promote`/`abort`. `muster_rollout_status` is answered from `muster status --json` (which embeds `version`, `image`, `strategy`, `rollout` per service; the result has `"source": "status --json (Fleet Cloud: …)"`). `muster_promote` / `muster_abort` return `is_error: true` "… is not available for remote servers yet …" without asking for approval, and the session context lists them in `remote.unavailable_tools`. muster-agent 0.6.0 adds `muster rollout status`, `muster promote` and `muster abort` to its default allowlist (agents installed earlier keep their saved `allowed_commands` until updated); using them from `muster ask --server` over Fleet Cloud is the next step on the CLI side.

## Redaction (client side, before anything leaves the machine; server re-applies)
Mask: values of keys matching /(pass(word)?|secret|token|api[_-]?key|private[_-]?key|credential|auth)/i in env/JSON/YAML/`KEY=VALUE`; bearer tokens; `mst_*` tokens; AWS keys (AKIA…), GitHub tokens (ghp_/gho_/github_pat_), Slack/Discord webhooks, JWTs, PEM blocks, URLs with user:pass@; anything from `.env`. Replace with `‹redacted›`.

## Bring your own AI (client-only)
`muster ask --provider anthropic|openai|openai-compatible|ollama` runs the agent loop in the CLI against the user's own provider, with none of the endpoints above. It offers the same tools (schemas in `lib/core/assistant_tools.json`) with the same client-side validation, approvals and redaction, and an open system prompt (`lib/core/assistant_prompt.md`, independent of the hosted prompt). For muster-tui it emits the same NDJSON events, with `session.plan: "byo"` plus `provider`/`model`. Guide: [assistant.md](assistant.md#bring-your-own-ai---provider).

## Opt-in
Per project: first use asks "Send redacted logs and config from <project> to the Muster Assistant?" and stores consent in `.muster/assistant.json` (gitignored) — or `muster ask --yes` in CI. Global kill switch: `muster settings --global assistant off`.

---

# Machine pairing with codes + QR (v1)

Goal: connecting a server takes one command and a tap. No copying long tokens.

## Flow
1. On the machine: `muster cloud connect` (bash CLI; installs/updates muster-agent if needed, then runs `muster-agent pair`), or directly `muster-agent pair [--name prod-1] [--project DIR] [--mode muster|push]`.
2. Agent → relay `POST /api/v1/pair/start` (public, rate-limited) body `{"name","hostname","os","arch","project_dir_set":bool,"agent_version"}` → `200 {"pair_code":"KX7-42QP","device_code":"<opaque>","verification_uri":"https://cloud.getmuster.dev/pair","verification_uri_complete":"https://cloud.getmuster.dev/pair?code=KX7-42QP","expires_in":600,"interval":3}`. Same unambiguous alphabet / format as device login codes; separate namespace.
3. Terminal shows the code large, the URL, and a QR code of `verification_uri_complete` (unicode half-block QR, quiet zone, works on dark and light terminals; `--no-qr` to hide; auto-hidden when not a TTY).
4. User opens the URL (QR from a phone works — the page is responsive) → Clerk sign-in → page shows: machine name, hostname, OS/arch, requesting IP (relay-recorded), agent version, requested time, and a warning ("Only approve if you just ran muster cloud connect on this machine"). User can rename the machine and pick Approve / Deny.
5. Dashboard (server-side, admin token) → `GET /api/v1/pair/{code}` (admin) for details; `POST /api/v1/pair/{code}/approve` body `{"org_id","user_id","name"?}` or `/deny`.
6. Agent polls `POST /api/v1/pair/token {"device_code"}` → `authorization_pending` / `slow_down` / `expired_token` / `access_denied`, or `200 {"join_token":"mst_agent_…","org_id","name","relay_url"}` (a fresh one-time join token bound to that org+name, short expiry). The agent then runs the existing enrollment (join token → node credential), saves config 0600, and prints next steps. Exactly-once redemption.
7. `muster cloud connect` then offers to install the agent as a system service (systemd on Linux, launchd on macOS) via `muster-agent install-service` (prints the unit, needs sudo only for the system-wide variant; supports `--user`).

## Also
- Dashboard "Connect a machine" shows, alongside the existing token method: "Easiest: run `muster cloud connect` on the server and scan the code" — plus a `/pair` page with a code entry box.
- `muster cloud login --qr` (laptop login) prints a QR of its verification URL too (bash: use `qrencode -t ansiutf8` if installed, otherwise skip silently — never a hard dependency).
- Relay: new admin endpoint `POST /api/v1/tokens/introspect` (for the assistant server) — see Auth above.
