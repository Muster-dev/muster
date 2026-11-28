# Deploy activity in Fleet Cloud

When this machine is signed in to Fleet Cloud (`muster cloud login`, or
`MUSTER_CLOUD_TOKEN` in CI), every finished **deploy, rollback, restart,
promote and abort**, including `muster fleet deploy|rollback|restart`, sends
one small event to your Fleet Cloud dashboard. The dashboard uses these
events for the activity feed and, on Muster Pro, for alerts (Slack, Discord,
email, webhooks).

```
$ muster deploy api
  …
  Deploy activity is shared with your Fleet Cloud account (names, versions, results — never logs or secrets). Turn off: muster settings --global cloud.activity off
```

That line is shown once per machine, the first time an event is sent.

## What is sent

| Field | Example | Notes |
|-------|---------|-------|
| `action` | `deploy` | `deploy`, `rollback`, `restart`, `promote`, `abort` |
| `result` | `success` | `success`, `failed`, `paused`, `cancelled` |
| `project` | `shop` | `project` from muster.json (else the directory's name) |
| `services[]` | `{"name": "api", "result": "success", "duration_s": 41, "version": "v1.4.2", "image": "ghcr.io/acme/api:v1.4.2", "strategy": "canary", "health": "healthy"}` | service keys, never display names or hook data |
| `duration_s` | `63` | whole command |
| `commit`, `branch` | `a1b2c3d`, `main` | short SHA and branch of the project checkout |
| `actor` | `ricky` | `deploy_name` setting, else git `user.name`, else the login name |
| `source` | `cli` | `cli`, `ci`, `tui`, `mcp`, `assistant` |
| `server`, `host` | `web-1` | short host name, or the fleet server's name in muster |
| `ci` | `{"provider": "github", "run_url": "https://github.com/acme/shop/actions/runs/42"}` | `null` outside CI |

**Never sent:** deploy or hook logs, hook contents, environment values,
secrets, credentials, IP addresses or file paths.

The client enforces this in several ways:

- Events are built only from the fields above. There is no free-text field.
- Every string goes through `redact_text` (`lib/core/redact.sh`, the same
  redactor `muster ask` uses). That covers tokens, keys, `KEY=value`
  secrets, the project's `.env` values and loaded `muster env` secrets. If
  redaction can't run (no `jq`), no event is sent.
- IPv4/IPv6 addresses become `‹ip›`. A value that looks like a path (`/…`,
  `~…`, `./…`, `C:\…`) becomes `‹path›`. Control characters are removed and
  every string is cut to 200 characters.
- The token goes to curl through stdin (`curl -K -`), never on the command
  line. It is never written to the queue.

## Turning it off

Any of these turns reporting off:

| Scope | How |
|-------|-----|
| This machine | `muster settings --global cloud.activity off` (`on` to turn it back on) |
| This project | `"cloud": {"activity": false}` in muster.json |
| One command / CI job | `MUSTER_CLOUD_ACTIVITY=0` |
| Everything | `muster cloud logout` (nothing is sent when you aren't signed in) |

`muster cloud status` shows whether reporting is on, and how many events are
queued:

```
  Activity: on (muster settings --global cloud.activity off to stop)
  Queued:   2 event(s) waiting to send
```

## Delivery

Sending never slows down or fails a deploy:

- The event goes out from a background `curl` (connect timeout 3s, total
  5s) after the command finishes. Errors print only with `MUSTER_DEBUG=1`.
- Every event is written to `~/.muster/activity-queue/` first (directory
  0700, files 0600). It is removed once the server accepts it (2xx).
- The queue keeps unsent events while offline, on 408/425/429 and on 5xx
  (except 501). It holds at most 200 events and drops the oldest. The next
  successful run sends everything waiting, oldest first.
- On any other 4xx (for example 401, 402 or 404) and on 501 the event is
  dropped, so a server without the endpoint doesn't build up a queue.
- On CI (`CI`, `GITHUB_ACTIONS`, …) muster waits for the send, up to 5s,
  because the runner may kill background jobs when the step ends. CI runs
  send only their own events and leave older queued ones alone.
- `MUSTER_ACTIVITY_SYNC=1` sends in the foreground (used by the tests).

Fleet deploys send one event per server, with `server` set to the fleet
name. A muster-mode server that is signed in to Fleet Cloud itself also
reports its own deploy, with full service detail. The dashboard can tell the
two apart by `host`.

## Reading it back

```bash
muster cloud activity              # last 20 events, newest first
muster cloud activity --limit 100  # 1–200
muster cloud activity --json       # {"events": […], "next_cursor": null}
muster cloud notify test           # Muster Pro: send a test alert to your channels
```

If the account isn't on Muster Pro, the server answers `402` and muster
prints an upgrade link. If the server doesn't have the endpoint yet (`404` or
`501`), muster says so and exits 1.

## HTTP contract

Base URL: `MUSTER_CLOUD_API`, else the global setting `cloud.api_url`, else
`https://cloud.getmuster.dev`. Every request carries these headers:

```
Authorization: Bearer <CLI token>   # mst_cli_… from muster cloud login, or MUSTER_CLOUD_TOKEN
X-Muster-Client: muster-cli/0.7.3 (macOS; bash 3.2)
Content-Type: application/json      # requests with a body
```

The header comes from `_muster_client_header` in `lib/core/cloud.sh`, which
the other Fleet Cloud clients share. Its format is
`muster-cli/<version> (<macOS|Linux|FreeBSD|Windows|unknown>; bash <major>.<minor>)`.

### POST /api/activity

The body is a single event:

```json
{
  "v": 1,
  "id": "3f0c1a52-7d4e-4b8a-9c2f-1e5d6a7b8c9d",
  "ts": "2026-11-28T22:02:00Z",
  "action": "deploy",
  "result": "failed",
  "project": "shop",
  "services": [
    {"name": "api", "result": "success", "duration_s": 41, "version": "v1.4.2",
     "image": "ghcr.io/acme/api:v1.4.2", "strategy": "rolling", "health": "healthy"},
    {"name": "worker", "result": "failed", "duration_s": 12, "version": null,
     "image": null, "strategy": "rolling", "health": null}
  ],
  "duration_s": 63,
  "commit": "a1b2c3d",
  "branch": "main",
  "actor": "ricky",
  "source": "ci",
  "server": "web-1",
  "host": "web-1",
  "ci": {"provider": "github", "run_url": "https://github.com/acme/shop/actions/runs/42"}
}
```

- `v`: schema version, always `1` for now. The server should accept unknown
  extra fields.
- `id`: a client-generated UUID and the **idempotency key**. A queued event
  can be sent twice (two muster processes flushing at once, or a timeout
  after the server stored it), so the server must dedupe on `id`.
- `ts`: when the command finished, RFC 3339 UTC. It can be hours old when
  the event was queued offline.
- `result`: `success`, `failed`, `paused` (a canary/blue-green rollout
  stopped at a gate and is waiting for `promote`) or `cancelled` (Ctrl+C).
- `services[].result`: `success`, `failed`, `paused`, `cancelled`,
  `rolled_back`, `skipped`, `not_run` (`--stop-on-failure`) or `unknown`.
- `services[].health`: `healthy`, `unhealthy`, `disabled` or `null`.
  `services[].duration_s` is `null` when unknown (anything but `deploy`).
- `services` can be empty: fleet deploys/rollbacks report the server as a
  whole.
- Nullable: `project`, `commit`, `branch`, `actor`, `server`, `host`, `ci`,
  `ci.run_url`, and every service field except `name` and `result`.
- `ci.provider`: `github`, `gitlab`, `buildkite`, `circleci`, `jenkins` or
  `other`.

How the client treats each response:

| Response | Client |
|----------|--------|
| `2xx` (`202 {"ok": true, "id": "…"}` suggested) | sent, removed from the queue |
| `408`, `425`, `429`, `5xx` except `501`, no connection | kept in the queue, retried on the next run |
| `400`, `401`, `403`, `402 {"error": "pro_required"}`, `404`, `413`, `422`, `501` | dropped |

The client sends one event per request and at most 200 per flush. Events are
under 4 KB, since strings are capped at 200 characters.

### GET /api/activity?limit=N

`limit` is 1–200 (the CLI default is 20). The response lists the account's
events, newest first:

```json
{"events": [ <event>, … ], "next_cursor": null}
```

`events` holds the stored event objects as POSTed. The server may add fields
such as `received_at`. `next_cursor` is reserved for paging (the CLI doesn't
page yet). Error codes: `401` (bad token), `402 {"error": "pro_required",
"upgrade_url": "https://…"}` if history is a paid feature, `404`/`501` if
the endpoint doesn't exist.

### POST /api/alerts/test

Request body: `{"v": 1, "host": "<short hostname>"}`. The server sends a test
alert to every alert channel configured for the account and replies:

```json
{"ok": true, "channels": [{"type": "slack", "name": "#deploys", "ok": true},
                          {"type": "email", "name": "ops@example.com", "ok": false, "error": "bounced"}]}
```

| Response | CLI |
|----------|-----|
| `200` | "Test alert sent" and one line per channel |
| `402 {"error": "pro_required", "upgrade_url"?}` | "Alerts are part of Muster Pro" + "Upgrade at <upgrade_url or <base>/billing>" (exit 1) |
| `422`/`409 {"error": "no_channels"}` | "No alert channels are set up yet" + "Add one at <base>/alerts" (exit 1) |
| `401`/`403` | "Not signed in…", "Run: muster cloud login" (exit 1) |
| `404`/`501` | "This Fleet Cloud server doesn't support alerts yet" (exit 1) |

## Implementation

- `lib/core/activity.sh`: controls, collection, event building, redaction,
  queue and delivery.
- `_activity_begin <action>` / `_activity_finish <action> <rc>` wrap
  `cmd_deploy`, `cmd_rollback`, `cmd_restart`, `cmd_promote`, `cmd_abort` and
  the fleet `deploy`/`rollback`/`restart` routes. They nest, and only the
  outermost call reports.
- `_history_log_event` (lib/commands/history.sh) records every service
  result with `_activity_note`, so new deploy paths are covered
  automatically. Deploys use the summary records (`_DR_*`) because they
  carry durations and health.
- The Ctrl+C paths (`_deploy_check_cancel`, `_ro_exit_cancelled`) report
  `cancelled` before `exit 130`.
- Source markers: `MUSTER_DEPLOY_SOURCE=mcp|assistant` (set by muster-mcp
  and `muster ask`), `MUSTER_MCP=1`, `MUSTER_ASK=1`, `MUSTER_CLIENT_UI`
  (any value means `tui`), and `_ci_detected` for `ci`.
- Tests: `tests/test_cloud_activity.sh` (mock API:
  `tests/fixtures/mock_activity.py`).
