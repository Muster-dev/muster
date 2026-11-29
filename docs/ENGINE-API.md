# Engine API (`--json`)

The machine-readable interface of the `muster` CLI. muster-tui, scripts and
CI drive muster through these commands; this page is the contract. Tests:
`tests/test_engine_api.sh`.

## Conventions

- **stdout is JSON only.** Streaming commands print NDJSON (one object per
  line); everything else prints a single JSON document. Human text
  (warnings, prompts, hook security messages) goes to stderr.
- **Errors before any output** are one document on stderr:
  `{"error":"<code>","message":"…"}` and a non-zero exit. Common codes:
  `auth_required`, `auth_failed`, `forbidden`, `usage`, `unknown_service`,
  `no_project`, `confirmation_required`, `dangerous_hooks`, `no_logs`,
  `unknown_server`, `unpaired`, `remote_failed`.
- **Errors inside a stream** are an event: `{"event":"error","reason":…}`
  followed by a `summary`.
- **Exit codes:** `0` ok, `1` failure, `130` cancelled (Ctrl+C / SIGTERM).
  `status --json` and `cloud status --json` exit 0 even when services are
  unhealthy or you're logged out — they report state.
- **Auth:** every `--json` command needs `MUSTER_TOKEN` (`muster auth create
  <name> --scope read|deploy|admin`). Read-only commands need `read`;
  commands that change something need `deploy`. Commands launched directly
  by muster-agent (Fleet Cloud) may run read-only commands without a token.
  Exceptions that never check `MUSTER_TOKEN` (local, read-only or
  developer/CI commands): `explain --json`, `verify --json`, and
  `env …`/`flag …` `--json` (see [env and flags](#env-and-flags)).
- **Strings** are escaped for tabs, quotes, backslashes and control
  characters; ESC is kept as `\u001b`, `\r` is dropped from log lines.
- **Forward compatibility:** new fields may be added at any time; ignore
  fields you don't know. Fields are only removed in a major version.
- Timestamps: `checked_at` is ISO-8601 with zone
  (`2026-11-26T13:40:05-05:00`); history `timestamp`/`ts` and lock
  `started` are local `YYYY-MM-DD HH:MM:SS`; hook `approved_at` is UTC
  ISO-8601 (`…Z`).

## Command index

| Command | Scope | Output |
|---------|-------|--------|
| `setup --scan --dry-run --json [--path P] [--stack S] [--namespace N]` | read | document |
| `status --json` | read | document |
| `history --json [--all] [service]` | read | array |
| `insights --json [service] [--days N]` | read | document |
| `doctor --json` | read | document |
| `hooks --json` / `hooks <svc> --json` / `hooks <svc> <hook> --json` | read | document |
| `hooks status --json` | read | document |
| `hooks approve --yes [service…] --json` | deploy | document |
| `deploy --json [--dry-run] [--stop-on-failure] [--from svc] [--yes] [--strategy S] [--version V] [--no-wait] [service…]` | deploy | NDJSON |
| `rollout status [service…] --json` | read | document |
| `rollout status [service…] --watch --json [--interval N]` | read | NDJSON |
| `promote <service> --json [--to N \| --full]` | deploy | NDJSON |
| `abort <service> --json` | deploy | NDJSON |
| `rollback <service> --json [--yes]` | deploy | NDJSON |
| `restart <service> --json [--yes]` | deploy | NDJSON |
| `logs <service> --json [--tail N] [--follow]` | read | NDJSON |
| `fleet list --json` | read | document |
| `fleet status [target] --json` | read | document |
| `fleet test [target] --json` | read | document |
| `fleet logs <server> <service> --json [--tail N]` | read | NDJSON |
| `fleet restart <server> [service…] --json --yes` | deploy | document |
| `fleet history <server> [service] --json [--all]` | read | array |
| `cloud status --json` | read | document |
| `cloud activity --json [--limit N]` | read | document |
| `cloud notify test --json` | deploy | document |
| `group list --json`, `group status <group> --json` | read | document |
| `projects --json` | read | document |
| `explain --json [service \| --log FILE]` | none (local) | document |
| `verify --json [--quick]` | none (local) | document |
| `env list\|get\|diff\|history\|check --json`, `flag list\|get\|set --json` | none (local) | document / array |

---

## setup --scan --dry-run --json

Runs the real scanner (project files, compose, k8s manifests, the live
cluster for k8s, dev start commands) and reports what `muster setup --scan`
would configure. Writes nothing. Accepts `--path`, `--stack`,
`--namespace`, `--name`, `--force`.

```json
{
  "dry_run": true,
  "project": "acme-store",
  "root": "/srv/acme-store",
  "stack": "compose",
  "detected_stack": "compose",
  "namespace": null,
  "cluster_scanned": false,
  "found": [{"file": "docker-compose.yml", "description": "Docker Compose config"}],
  "services": [
    {"key": "redis", "name": "Redis", "detected_as": "redis", "role": "infra", "kind": "infra",
     "image": null, "port": 6379,
     "health": {"type": "tcp", "port": 6379, "timeout": 10, "enabled": true},
     "credentials": {"mode": "off"}, "skip_deploy": false,
     "hooks_template": "compose/infra", "source_files": ["docker-compose.yml"]},
    {"key": "api", "name": "API Server", "detected_as": "api", "role": "app", "kind": "build",
     "image": null, "port": 8080,
     "health": {"type": "tcp", "port": 8080, "timeout": 10, "enabled": true},
     "credentials": {"mode": "off"}, "skip_deploy": false,
     "hooks_template": "compose", "source_files": ["docker-compose.yml", "api/Dockerfile"]}
  ],
  "deploy_order": ["redis", "api"],
  "deploy_scripts": [
    {"file": "k8s-deploy.sh", "command": "./k8s-deploy.sh",
     "suggestion": "muster setup --deploy-cmd api=\"./k8s-deploy.sh\""}
  ],
  "warnings": []
}
```

- `role`: `infra` (known infrastructure: redis, postgres, …) or `app`.
  `kind`: `infra`, `build` (has a Dockerfile) or `app`.
- `health`: `{"enabled":false}` or `{type: http, endpoint, port, timeout,
  enabled}` / `{type: tcp, port, …}` / `{type: command, command, …}`.
- `hooks_template`: template directory under `templates/hooks/`
  (`k8s`, `k8s/infra`, `compose`, `docker/infra`, `dev`, `bare`, …) or
  `stub`.
- `image`: default image the infra template pulls (null for compose, which
  uses the compose file's image, and for app services).
- k8s services add `"k8s": {"deployment", "namespace"}`; dev services add
  `"dev": {"start_cmd", "port"}`. `skip_deploy` is true for services found
  in files but not as a deployment in the scanned cluster.
- `warnings`: scanner messages (cluster unreachable, …), "Config already
  exists" (setup would need `--force`), "No services detected".
- `deploy_scripts`: deploy scripts the project already has (`deploy.sh`,
  `*-deploy.sh`, `deploy/*.sh`, `scripts/deploy.sh`, a Makefile `deploy:`
  target → `make deploy`, a justfile `deploy` recipe → `just deploy`), with
  the `--deploy-cmd` line that would wire one to the first app service.
  Suggestions only: setup never uses them without `--deploy-cmd` (or a yes in
  the interactive wizard). Empty array when none.

## status --json

```json
{
  "project": "acme-store",
  "muster_version": "0.7.1",
  "checked_at": "2026-11-26T13:40:05-05:00",
  "deploying": false,
  "deploy_lock": null,
  "services": {
    "api": {
      "name": "API Server", "status": "unhealthy", "health_type": "http",
      "stack": "k8s",
      "health": {"type": "http", "port": 8080, "endpoint": "/health", "command": null, "timeout": 10, "enabled": true},
      "target": "http://localhost:8080/health",
      "remote": null,
      "last_deploy": {"ts": "2026-11-26 13:38:00", "status": "ok", "commit": "4f2a9c1", "source": "local"},
      "locked_by": null,
      "deploying": false,
      "replicas": {"ready": 2, "desired": 3},
      "version": "v1.4.1",
      "image": "registry.acme.dev/api:v1.4.1",
      "revision": 13,
      "strategy": "canary",
      "rollout": null
    }
  }
}
```

- `status`: `healthy`, `unhealthy`, `disabled`, `no_health_check`, or
  `blocked` (health hook failed the security check; see `hooks status`).
  Disabled / no-check / blocked entries also carry `detail`; for `blocked`
  it says whether muster.json changed since it was approved, a hook changed,
  or the hook contains a dangerous command.
- `stack`: `k8s`, `compose`, `docker`, `dev` or `bare` (from config + hooks).
- `target`: what the health check aims at (URL, `tcp://host:port`, or the
  command), null when unknown.
- `remote`: `user@host[:port]` for remote services.
- `last_deploy`: latest deploy event from history, or null. Its `status`
  is one of the [history](#history---json) values (`unhealthy` included).
- `locked_by` (`{user, host, source, pid, started}`) / `deploying`: a
  deploy of this service is running (any terminal or machine).
- Top-level `deploying` / `deploy_lock` (`{user, pid, started, services}`):
  a project-wide deploy or rollback holds the lock.
- `muster_version`: the muster that answered (added after 0.7.0; older
  versions omit it).
- `replicas`: k8s only, when kubectl answers within 5s; otherwise null.
- `version` / `image` / `revision` (added in 0.8): what the service runs.
  k8s (local kubectl): read from the cluster (stable/active Deployment for
  blue-green and canary, newest ReplicaSet for rolling; version = the
  `muster.dev/version` label, else the image tag, else `sha256:<7>` for a
  digest). Other stacks: the last successful deploy/promote in history
  (`version`, else `commit`); `image`/`revision` null.
- `strategy`: `rolling`, `blue-green` or `canary` (from muster.json).
- `rollout`: the [rollout object](#rollout-object) while a blue-green/canary
  rollout is in progress, or while a rolling update has more than one live
  ReplicaSet; otherwise null.

## history --json

Array, oldest first (last 20 unless `--all`):

```json
[{"timestamp": "2026-11-26 13:40:05", "service": "api", "action": "deploy", "status": "ok", "commit": "4f2a9c1", "source": "local",
  "version": "4f2a9c1", "image": "registry.acme.dev/api:4f2a9c1", "strategy": "rolling"}]
```

`action`: `deploy`, `rollback`, `restart`, `promote`, `abort`. `status`:
`ok`, `failed`, `cancelled`, `unhealthy`. `unhealthy` (added after 0.8.1)
is a rolling deploy whose hook succeeded but whose post-deploy health check
failed; the event also carries `"health": "unhealthy"`. Earlier versions
logged these as `ok`. Treat unknown status values as not-ok.
`source`: `local` or the fleet/group deployer.
`version`, `image`, `strategy` (added in 0.8) are null for entries written
before them or when unknown.

Every entry also has `duration`, `exit_code`, `phases` and `cache` (added
in 0.9; null unless the deploy recorded timing, see
[Deploy timing fields](#deploy-timing-fields)):

```json
{"timestamp": "2026-11-28 10:15:40", "service": "api", "action": "deploy", "status": "ok", "commit": "4f2a9c1", "source": "local",
  "version": "4f2a9c1", "image": null, "strategy": "rolling", "duration": 95, "exit_code": 0,
  "phases": {"preflight": 2, "git_pull": 3, "hook": 70, "build": 40, "health": 5, "total": 95},
  "cache": {"steps": 12, "cached": 10, "ratio": 0.83, "context_bytes": 2340000, "buildkit": true, "build_source": "log"}}
```

## Deploy timing fields

Since 0.9 every `deploy` event a deploy writes to
`.muster/logs/deploy-events.log` carries additive timing fields (older
lines and fleet/group events don't; readers must treat every field as
optional). Written by `lib/core/perf.sh`; consumed by `muster insights`
and the Fleet Cloud activity reporter.

```json
{"ts":"2026-11-28 10:15:40","service":"api","action":"deploy","status":"ok","commit":"4f2a9c1","version":"4f2a9c1","strategy":"rolling",
 "run_id":"20261128T101405-4242","duration":95,"exit_code":0,"health":"healthy",
 "phases":{"preflight":2,"git_pull":3,"hook":70,"build":40,"image_pull":12,"rollout_wait":15,"health":5,"total":95},
 "cache":{"steps":12,"cached":10,"ratio":0.83,"context_bytes":2340000,"buildkit":true,"build_source":"log"}}
```

| Field | Meaning |
|-------|---------|
| `run_id` | Same for every service of one `muster deploy` run |
| `duration` | Seconds for this attempt (git pull → health check); excludes prompts/menus after it |
| `exit_code` | Deploy hook exit code (124 = timeout, 130 = cancelled) |
| `health` | `healthy`, `unhealthy` or `disabled` (rolling deploys). With `unhealthy` the event's `status` is `"unhealthy"`, not `"ok"`; insights counts it as a failure in the `health` phase |
| `failed_phase` | On `failed`: `hook`, `rollout` or `blocked` (security gate) |
| `phases.preflight` | Preflight checks (first service of a run only) |
| `phases.git_pull` | Auto `git pull` before the hook |
| `phases.hook` | The deploy hook, wall time |
| `phases.build` | Docker build time parsed from the hook log (BuildKit `#N DONE Xs`, uncached steps); with the legacy builder the whole hook (`cache.build_source: "hook"`). Part of `hook` |
| `phases.image_pull` | kubelet `Successfully pulled image … in Xs` lines in the log. Part of `hook` |
| `phases.rollout_wait` | Last `N/M pods ready (Xs)` of the k8s templates' rollout wait. Part of `hook` |
| `phases.rollout` | Blue-green/canary engine time (scale, gates, bakes, traffic), excluding the hook |
| `phases.health` | Post-deploy health check (rolling) |
| `phases.total` | Same as `duration` |
| `cache.steps` / `cache.cached` / `cache.ratio` | Docker build steps, cache hits (`CACHED` / `Using cache`) and their ratio |
| `cache.context_bytes` | Largest build context sent (`transferring context` / `Sending build context`) |
| `cache.buildkit` | `false` when the log shows the legacy builder |
| `rollout_steps` | Blue-green/canary: `[{"step","weight","status","seconds"}]`, one per step boundary |

Rollout stable-version snapshots written at the start of a blue-green/canary
deploy (`action: "rollback"`) carry `"snapshot": true`.

## insights --json

`insights --json [service] [--days N]` (default 30 days; the previous
period of the same length is used for trends). One document:

```json
{"project": "shop", "generated_at": "2026-11-28 10:20:00", "days": 30, "service_filter": null,
 "window": {"from": "2026-10-29 10:20:00", "to": "2026-11-28 10:20:00"},
 "summary": {"deploys": 61, "ok": 57, "failed": 4, "success_rate": 0.93, "total_seconds": 8428, "timed": 61,
   "median_seconds": 135, "previous": {"deploys": 20, "total_seconds": 1980, "median_seconds": 99},
   "fastest": {"service": "redis", "median_seconds": 14}, "slowest": {"service": "payments", "median_seconds": 720},
   "rollbacks": 1, "weekly": [{"start": "2026-10-31", "deploys": 12, "seconds": 1460}]},
 "services": [
   {"service": "api", "deploys": 20, "ok": 20, "failed": 0, "cancelled": 0, "success_rate": 1, "timed": 20,
    "median_seconds": 134, "p95_seconds": 135, "mean_seconds": 120, "previous_median_seconds": 99, "previous_deploys": 20,
    "trend_pct": 35, "durations": [100, 98, 135],
    "phases": {"preflight": 1, "git_pull": 3, "build": 77, "rollout_wait": 0, "deploy": 24, "rollout": 0, "health": 11},
    "previous_phases": {"…": 0}, "slowest_phase": {"name": "build", "seconds": 77, "share": 0.66},
    "image_pull_seconds": null, "mttr_seconds": null, "incidents": 0, "rollbacks": 0, "rollback_rate": 0,
    "per_week": 4.7, "per_month": 20, "unchanged": 0,
    "cache": {"samples": 10, "ratio": 0.17, "context_bytes": 180000000, "legacy_builder": false, "build_source": "log"},
    "failed_phases": [], "canary": {"deploys": 0, "bake_seconds": null, "aborted": 0}, "last_deploy": "2026-11-27 18:02:11"}],
 "suggestions": [
   {"id": "docker_cache_miss", "service": "api", "title": "api: Dockerfile copies all source before installing dependencies",
    "why": "Only 17% of build steps hit the layer cache over 10 builds (avg build 1m35s). …",
    "savings_per_deploy_seconds": 47, "savings_per_month_seconds": 946,
    "fix": {"label": "Copy the dependency manifests and install before COPY . . in Dockerfile", "command": null,
            "snippet": "COPY package.json package-lock.json ./\nRUN npm ci\nCOPY . ."},
    "auto_fix": null}]}
```

- All durations are whole seconds; null when there is no data (`trend_pct`
  needs 2+ timed deploys in both periods).
- `services[].phases` are averages over successful timed deploys, split
  into non-overlapping segments for a stacked bar: `deploy` is the hook
  minus `build` and `rollout_wait`.
- `durations`: the last 24 successful deploy durations, oldest first.
- `mttr_seconds`: mean time from the first failure of a streak to the next
  successful deploy, real rollback, promote or abort.
- `rollbacks` / `rollback_rate`: real rollbacks and aborts (rollout
  snapshots excluded) per deploy.
- `unchanged`: successful deploys that shipped the same commit as the
  successful deploy before them.
- `suggestions` are ranked by `savings_per_month_seconds` (estimated:
  saving per deploy × deploys per month at the current rate). `id` is one
  of the rules in [docs/insights.md](insights.md). `fix.command` is a
  command to run, `fix.snippet` text to paste (newline-separated).
  `auto_fix: "dockerignore"` means `muster insights --fix` can apply it.
- Fleet (`fleet:<machine>`) events are not included.
- Errors: `{"error":"unknown_service","service":…}`, `{"error":"insights_failed"}` (exit 1).

## doctor --json

```json
{"pass": 18, "warnings": 2, "failures": 1, "fixable": 2,
 "checks": [
   {"name": "1 hook scripts not executable (--fix)", "status": "fail", "category": "Configuration",
    "fixable": true, "fix": "chmod +x the hook scripts"},
   {"name": "Docker installed but daemon not running", "status": "warn", "category": "Platform & Tools",
    "fixable": false, "fix": null}
 ]}
```

`status`: `pass`, `warn`, `fail`. `fixable` is true when `muster doctor
--fix` repairs it; `fix` says what it would do. Top-level `fixable` counts
them.

## hooks status --json

Approval state of every file under `.muster/hooks/` on this machine (the
trust store under `~/.muster/trust/`), plus `muster.json` and `.env`.

```json
{
  "approved": false,
  "security_enabled": true,
  "trust_dir": "/Users/me/.muster/trust/362f…",
  "manifest": "/Users/me/.muster/trust/362f…/hooks.manifest",
  "signature": "valid",
  "files": [
    {"service": "api", "file": "deploy.sh", "key": "api/deploy.sh", "path": ".muster/hooks/api/deploy.sh",
     "state": "changed", "approved_at": "2026-11-26T18:02:11Z",
     "approved_copy": "/Users/me/.muster/trust/362f…/approved/api/deploy.sh", "dangerous": [], "shared": false},
    {"service": null, "file": "_common.sh", "key": "_shared/_common.sh", "path": ".muster/hooks/_common.sh",
     "state": "new", "approved_at": null, "approved_copy": null, "dangerous": [], "shared": true}
  ],
  "config": {"service": null, "file": "muster.json", "key": "_config/muster.json", "path": "muster.json",
             "state": "approved", "approved_at": "…", "approved_copy": "…", "dangerous": [], "shared": false},
  "env": null,
  "pending": ["api/deploy.sh", "_shared/_common.sh"]
}
```

- `files` order: each service directory's `*.sh` and `justfile`, then
  shared files (`_shared/…`, sorted), then approved files that are gone.
- `shared: true` for files every service's approval depends on (hooks can
  source them). Two kinds:
  - `_shared/<path>` keys (`service: null`): top-level files such as
    `_common.sh`, anything two or more directories deep
    (`_shared/lib/sub/util.sh`), and files other than `*.sh`/`justfile`
    in a first-level directory (`_shared/api/config.yaml`).
  - hooks (`*.sh`, `justfile`) of a first-level directory that isn't a
    service in `muster.json`, such as `lib/`: they keep their `lib/util.sh`
    key and `service` is the directory name.

  A change to any shared file blocks every service's deploy, rollback and
  restart until it's approved, and approving any service (or everything)
  approves the shared files too. `dangerous` is checked only for shared
  shell files (`*.sh`, `*.bash`, `justfile`).
- Upgrading from a version without shared entries: approved hooks stay
  approved; existing shared files show as `new` and are approved once.
- `state`: `approved`, `changed` (differs from the approved version), `new`
  (never approved here), `missing` (approved, file gone — not pending).
- `signature`: `valid`, `invalid` (manifest tampered — everything is `new`),
  `unsigned`, `none` (nothing approved yet — everything is `new`).
- `approved_copy`: the approved version, for diffs; null if none.
- `dangerous`: `"line N: description"` for each dangerous pattern found.
- `env`: present when `.env` exists or was approved.
- `pending`: keys a deploy would stop on (`hooks_not_approved`).
- `security_enabled: false` when `hook_security` is `off` globally
  (nothing is enforced then).

## hooks approve --yes [service…] --json

Approves what's pending without a prompt (no sudo; `--yes` is the
confirmation). With services, approves their pending hooks, pending shared
files (`_shared/…` and helper-directory hooks) and a changed `muster.json`,
as `deploy --yes` does; without, approves everything including `.env`.

```json
{"ok": true, "count": 2,
 "approved": [{"key": "api/deploy.sh", "was": "changed"}, {"key": "_config/muster.json", "was": "changed"}],
 "services": ["api"], "trust_dir": "/Users/me/.muster/trust/362f…"}
```

Errors (stderr, exit 1): `confirmation_required` (no `--yes`),
`unknown_service`, `no_project`, and

```json
{"error": "dangerous_hooks", "message": "…", "files": [{"key": "web/deploy.sh", "issue": "line 4: Remote code execution (curl pipe bash)"}]}
```

## hooks --json (inventory)

- `hooks --json`: `{"services":[{"name","hooks":[{"name","exists","executable","lines"}]}]}`
- `hooks <svc> --json`: `{"service","hooks":[…]}`
- `hooks <svc> <hook> --json`: `{"service","hook","exists","executable","lines","path","content"}`

## deploy --json

NDJSON, in order:

| Event | Fields |
|-------|--------|
| `error` | `reason`, `message`, `services` (+ `files` for `hooks_not_approved`); then `summary` |
| `dry_run` | `service`, `name`, `index`, `total`, `hook`, `hook_lines`, `strategy` (normalized strategy object) (with `--dry-run`) |
| `skipped` | `service`, `reason` (`no_hook`, `locked`, `rollout_in_progress` + `message`) |
| `start` | `service`, `name`, `index`, `total`, `log_file` (+ `strategy`, `version` for blue-green/canary) |
| `git_pull` | `service`, `status` (`pulling`/`done`/`failed`), `remote`, `branch`, `exit_code` |
| `log` | `service`, `line` |
| `done` | `service`, `status` (`success`/`failed`/`timeout`/`blocked`, and for blue-green/canary `paused`/`aborted`), `exit_code`, `timeout`; blue-green/canary add `strategy`, `rollout_state` |
| `rollout_step` `traffic_shift` `analysis` `promoted` `aborted` | blue-green/canary progress, see [Rollout events](#rollout-events) |
| `verify_warning` | `service`, `message` |
| `diagnosis` | after a failed k8s `done`, see below |
| `hint` | after a failed `done` when the offline rules engine matches, see below |
| `health` | `service`, `status` (`checking`/`healthy`/`unhealthy`) |
| `stopped` | `reason: "failure"`, `after`, `remaining` (`--stop-on-failure`) |
| `cancelled` | `service`, `exit_code: 130` (+ `safe_version` when a rollout was interrupted) |
| `complete` | `total`, `dry_run` |
| `summary` | see below (not for `--dry-run`) |

`error` reasons: `hooks_not_approved` (`files: [{key, state}]`, fix with
`hooks approve --yes`), `preflight_failed` (`message`: missing/unreachable
docker, compose or kubectl), `unknown_service` (`--from` target not in the
deploy), `strategy_unsupported` (`--strategy blue-green|canary` for a service
without `k8s.deployment`).

```json
{"event":"error","reason":"hooks_not_approved","message":"Hooks changed or not approved on this machine (muster hooks status --json)",
 "files":[{"key":"api/deploy.sh","state":"changed"}],"services":["api","web"]}
```

```json
{"event":"summary","total":3,"deployed":1,"failed":1,"skipped":0,"not_run":1,"rolled_back":0,"paused":0,
 "duration":42,"exit_code":1,"stopped_early":true,
 "services":[
   {"service":"api","name":"API Server","result":"deployed","duration":30,"health":"healthy","log_file":"…/api-deploy-20261126-134005.log",
    "version":"4f2a9c1","image":"registry.acme.dev/api:latest","strategy":"rolling","rollout_state":null,
    "phases":{"preflight":1,"hook":24,"build":15,"health":4,"total":30}},
   {"service":"web","name":"Web","result":"failed","duration":12,"health":"-","log_file":"…"},
   {"service":"worker","name":"Worker","result":"not_run","duration":0,"health":"-","log_file":""}]}
```

`result`: `deployed`, `failed`, `skipped`, `not_run`, `rolled back`, and
`paused` (blue-green awaiting promotion / canary at a manual step or after
`--no-wait`; not an error, exit code 0). A blue-green/canary that failed its
gates and restored stable is `rolled back` (an error).
`health`: `healthy`, `unhealthy`, `disabled`, `-`.
Per-service `version`, `image`, `strategy`, `rollout_state` and the top-level
`paused` count were added in 0.8 (`image` needs a local kubectl; null
otherwise). Per-service `phases` (0.9) is the same object as in the events
log ([Deploy timing fields](#deploy-timing-fields)), or null for services
that didn't run.

Flags:

- `--stop-on-failure`: end after the first service that fails (deploy
  failed, timed out, blocked, unhealthy, or locked); the rest are
  `not_run`. Without it, JSON mode records the failure and continues.
- `--from <svc>`: start at that service in deploy order (after
  `deploy_phases`), e.g. to resume after a fix. Combine with service names
  to resume inside a selection.
- `--yes` / `MUSTER_APPROVE_HOOKS=1`: approve pending hooks first.
- `--strategy rolling|blue-green|canary`: override muster.json for this run.
- `--version V`: version label (exported as `MUSTER_DEPLOY_VERSION`).
- `--no-wait`: blue-green/canary stop after the first step with `paused`.

### hint

```json
{"event":"hint","service":"api","hint":{"id":"port_in_use",
 "title":"Port 8080 is already in use by Python (PID 77066).",
 "try":"Stop it (kill 77066) if it's a leftover, or change the port this service uses.",
 "fix":{"label":"Stop Python (PID 77066) on port 8080","command":"kill 77066","internal":false},
 "docs":"https://getmuster.dev/docs/troubleshooting#port-in-use","line":"…matched log line…"}}
```

Emitted by `deploy --json` (and rollback) after a failed `done` when a rule in
`lib/core/hints.sh` matches. `fix` is `null` when there's no safe fix;
`internal: true` means a built-in muster.json edit. Never run `fix.command`
yourself: ask the user, then run `muster explain <service> --fix --yes`, which
re-derives and validates the command. `muster explain --json` returns the same
object under `hint`, next to `service`, `action`, `exit_code`, `log` and `matched`.

### diagnosis

```json
{"event":"diagnosis","service":"api","kind":"k8s","pattern":"ImagePullBackOff",
 "summary":"Can't pull container image","hint":"Check registry auth, image name, and tag",
 "patterns":[{"pattern":"ImagePullBackOff","summary":"…","hint":"…"}],
 "deployment":"acme-api","namespace":"acme","pod":"acme-api-7d9c-xk2","pod_status":"0/1 ImagePullBackOff",
 "details":["Events:","  Warning  Failed  …"],"log_tail":["…"],"logs":["…"]}
```

Only for k8s services with kubectl. `pattern` is the first match of
`ErrImageNeverPull`, `ImagePullBackOff`, `InvalidImageName`, `OOMKilled`,
`CrashLoopBackOff`, `CreateContainerConfigError`, `RunContainerError`,
`Unschedulable`, `SecretNotFound`, `PVCNotFound`, `VersionMismatch`, or
`unknown` (then `hint` names the `kubectl describe` to run). `patterns`
lists every match. `details`: the pod's Events section (last 15 lines).
`log_tail` (alias `logs`): current + previous container logs (last 30).
Also emitted by `rollback --json` and `restart --json`.

## rollback \<service\> --json

Same events as deploy for one service: `start` (with `"action":"rollback"`),
`log`, `done`, `diagnosis`, `health`, then

```json
{"event":"summary","action":"rollback","total":1,"rolled_back":1,"failed":0,"duration":8,"exit_code":0,
 "services":[{"service":"api","name":"API Server","result":"rolled back","duration":8,"health":"healthy","log_file":"…"}]}
```

`result`: `rolled back`, `failed`, `skipped` (didn't run). Pre-run
problems are `error` events with `reason` `no_hook`, `locked`,
`hooks_not_approved` (with `files`), followed by the summary. No service
name: `{"error":"usage"}` on stderr. Exit 0 only when rolled back and not
unhealthy. The `health` event waits up to `MUSTER_HEALTH_WAIT` seconds
(default 30, polled every 2 s) for the service to pass its check.

## restart \<service\> --json

```json
{"event":"start","service":"api","name":"API Server","action":"restart","method":"k8s","stack":"k8s","index":1,"total":1,"log_file":"…"}
```

then `log`, `done`, `diagnosis`, `health`, and a `summary` like rollback's
with `"action":"restart"`, `"restarted": 0|1` and `result` `restarted` /
`failed` / `skipped`. As with rollback, `health` waits up to
`MUSTER_HEALTH_WAIT` seconds (default 30). `method`: `hook` (restart.sh / justfile recipe),
`k8s` (`kubectl rollout restart` + `rollout status`), `compose`
(`docker compose restart`), `docker` (`docker restart`). When none applies
(bare, dev) the first line is

```json
{"event":"restart","service":"api","method":"redeploy","stack":"bare","message":"No restart hook and no built-in restart for bare services — redeploying api instead (no rollback)"}
```

followed by a normal `deploy --json` stream for that service.

## logs \<service\> --json [--tail N] [--follow]

```json
{"event":"log","service":"api","source":"kubectl","line":"GET /health 200"}
{"event":"end","service":"api","source":"kubectl","exit_code":0}
```

- `--tail N`: last N lines, then `end`. Uses the stack's log command:
  `source` `kubectl`, `docker compose`, `docker`, `file` (dev), otherwise
  `hook` (the logs hook) or `deploy_log` (latest deploy log).
  k8s services report `hook` when `.muster/hooks/<svc>/logs.sh` is
  executable and isn't the unedited hook setup generated; `kubectl` only
  without one. muster's own kubectl uses `k8s.kubeconfig` from muster.json
  (else the inherited `KUBECONFIG`).
- A logs hook runs with `MUSTER_LOGS_TAIL=N`, `MUSTER_LOGS_FOLLOW=0|1` and the
  usual hook env (`MUSTER_K8S_*`, `KUBECONFIG`, `MUSTER_CRED_*`; over SSH for
  remote services). Without `--follow` it is stopped after 5s (30s when the
  hook reads `MUSTER_LOGS_TAIL`/`MUSTER_LOGS_FOLLOW`) and `end.exit_code` is
  0; a hook that exits by itself reports its own exit code (non-zero exits 1
  from `muster logs` too).
- `--tail N --follow`: last N lines, then keeps streaming until killed.
- `--json` alone: follows the usual source (logs hook / just recipe /
  latest deploy log) until killed.
- No source: `{"error":"no_logs"}` on stderr, exit 1.

Without `--json`, `muster logs <svc> --tail N` prints the raw lines.

## fleet list --json

Same shape for `remotes.json` and fleet directories:

```json
{"source": "fleet_dirs",
 "machines": [{"name": "prod-1", "host": "10.0.0.5", "user": "deploy", "port": 22, "transport": "ssh",
               "mode": "muster", "hook_mode": "manual", "project_dir": "/opt/acme", "identity_file": null,
               "fleet": "default", "group": "prod", "paired": true}],
 "groups": [{"name": "prod", "fleet": "default", "machines": ["prod-1"]}]}
```

`source`: `remotes.json`, `fleet_dirs`, `none`. `transport`: `ssh`/`cloud`.
`mode`: `muster` (remote runs muster) / `push` (hooks piped over SSH).
`paired`: ready to run muster commands without SSH pairing: a muster-mode SSH
server has an auth token. Always true for push servers (no muster there) and
cloud servers (the Fleet Cloud relay authenticates; there is no pairing
token). It is read from config only; use `fleet test --json` to check the
agent is actually reachable. `fleet deploy --dry-run` uses the same rule.
`fleet` is `""` and `group` may be null for `remotes.json` machines.

## fleet status [target] --json

```json
{"status": [
  {"machine": "prod-1", "host": "10.0.0.5", "user": "deploy", "port": 22, "transport": "ssh", "mode": "muster",
   "reachable": true, "healthy": 2, "total": 3, "error": null, "muster_version": "",
   "services": [{"service": "api", "name": "API Server", "status": "healthy", "health_type": "http"}]}
]}
```

`services` is that machine's own `status --json` services as an array
(null when unavailable). `error`: `unreachable`, `unpaired`, `no status`,
`no status from agent`, or null. `muster_version`: from the server's own
`status --json` (no extra round trip); `""` when unknown, which includes
every server running muster 0.7.0 or older.

## fleet test [target] --json

```json
{"servers": [
  {"name": "byricky", "transport": "cloud", "mode": "muster", "ok": true,
   "connect": "ok", "muster": "ok", "latency_ms": 276, "error": ""}
 ], "passed": 1, "failed": 0}
```

Exit 0 when every server passed, else 1. `target`: a server, a group, or
omitted for all servers.

- `connect`: `ok`/`fail` — SSH `echo ok`, or the relay ping for cloud.
- `muster`: `ok`/`fail`, or `skip` for push servers and when `connect`
  failed (not checked). Muster mode checks `status --json` on the agent
  (cloud) or that the stored token works (SSH); an unpaired SSH server is
  `fail`.
- `latency_ms`: integer ms for the connectivity check only. Resolution
  depends on the machine running the command: `$EPOCHREALTIME` (bash 5),
  GNU `date +%s%N`, perl `Time::HiRes`, or whole seconds × 1000 when none
  of those exist.
- `error`: short reason when `ok` is false (`SSH connection failed`,
  `cloud agent is not connected to the relay`, `muster-tunnel is not
  installed on this computer`, `muster did not answer on the agent`,
  `unpaired: run muster fleet pair …`, `not in the fleet config`), else `""`.

## fleet logs \<server\> \<service\> --json [--tail N]

Runs `muster logs <service> --tail N --json` on the server and passes its
NDJSON through unchanged (see `logs --json`); non-JSON output goes to
stderr. `N` defaults to 100, max 1000 (larger values are capped). No
`--follow`.

- Cloud servers: sent as plain argv through the relay; read-only commands
  run on the agent without a `MUSTER_TOKEN`.
- SSH muster-mode servers: `MUSTER_TOKEN=<paired token> muster logs …` in
  the server's project dir (`unpaired` error without a token).
- Push servers (no muster there): runs this project's
  `.muster/hooks/<service>/logs.sh` on the server for at most 5s with
  `MUSTER_LOGS_TAIL=N` and wraps each line as
  `{"event":"log","service":…,"source":"hook","line":…}`, then `end`.

Errors: `usage` (missing args, service not `^[A-Za-z0-9_.-]+$`, bad
`--tail`, `--follow`), `unknown_server`, `unpaired`, `no_logs`. A remote
`{"error":…}` document (e.g. `unknown_service`) is forwarded as is; other
remote failures are `remote_failed`. Exit code is the remote one.

## fleet restart \<server\> [service…] --json --yes

```json
{"server": "byricky", "results": [{"service": "web", "ok": true, "error": ""}]}
```

Runs `muster restart <service>` on the server for each service (default:
this project's deploy order, skipping `skip_deploy`). Exit 0 when all
succeeded. Needs `--yes` without a TTY (`confirmation_required`).
`error`: short reason when `ok` is false, e.g. hooks not approved on the
server, the cloud agent's allowlist refusing `muster restart`, or
`push mode needs a restart hook`. Push servers run this project's
`.muster/hooks/<service>/restart.sh` remotely. Restart hooks must be
approved on the server itself (`muster hooks approve` there).

## fleet history \<server\> [service] --json [--all]

Runs `muster history [--all] --json [service]` on a muster-mode server and
prints its array unchanged (same shape as `history --json`); other output
goes to stderr. Cloud servers: plain argv through the relay, no token. SSH
servers: with the paired token as `MUSTER_TOKEN`.

Errors: `usage`, `no_fleet`, `unknown_server`, `push_mode` (history lives on
the machine that deploys a push server), `remote_failed`. A remote
`{"error":…}` document is passed through on stdout.

## cloud status --json

```json
{"logged_in": true, "name": "Ricky's MacBook", "org_id": "org_1", "org": "org_1",
 "relay": "https://relay.getmuster.dev", "relay_reachable": true, "client_outdated": false,
 "tunnel_installed": true, "tunnel_path": "/usr/local/bin/muster-tunnel"}
```

`client_outdated` is `true` when the relay answered the health check with `426 Upgrade Required`
(this muster is too old for Fleet Cloud; see the `X-Muster-Client` contract in
[assistant-and-pairing.md](assistant-and-pairing.md)).

Deploy activity reporting ([cloud-activity.md](cloud-activity.md)) changes no
existing JSON shape: it runs after the command, prints nothing on stdout, and
its one-time notice goes to stderr. `MUSTER_CLIENT_UI` set by a client (e.g.
muster-tui) marks events as `"source": "tui"`.

## cloud activity --json [--limit N]

Recent events from the account's dashboard (`GET /api/activity`), newest first.
`--limit` 1–200 (default 20). Each event is the object documented in
[cloud-activity.md](cloud-activity.md#the-event).

```json
{"events": [{"v": 1, "id": "…", "ts": "2026-11-28T22:02:00Z", "action": "deploy",
             "result": "success", "project": "demo", "services": […], …}],
 "next_cursor": null}
```

Errors (exit 1): `{"error", "message", "http_status", "hint"?, "upgrade_url"?}`
with `error` one of `not_logged_in`, `pro_required` (HTTP 402),
`not_available` (404/501: the server side isn't live), `network_error`,
`usage`, `http_<code>`.

## cloud notify test --json

`POST /api/alerts/test`: the server sends a test alert to every configured
channel.

```json
{"ok": true, "channels": [{"type": "slack", "name": "#deploys", "ok": true},
                          {"type": "webhook", "name": "pager", "ok": false, "error": "HTTP 500"}]}
```

Errors as for `cloud activity`, plus `no_channels` (nothing configured; `hint`
links the alerts page).

## env and flags

`muster env` and `muster flag` ([env.md](env.md)) are local developer and CI commands. They are **not** gated by
`MUSTER_TOKEN`, so CI can run `env check --json` without an API token; the gate comes in Phase 2 with the muster-tui
screen. Secret values never appear in this output except with `env get --reveal`.

- `env list [--env E] [--show-values] --json` →
  `{"env","keys":[{"key","type","source","secret","value","fingerprint","description"}]}`.
  `value` is `null` for secrets unless you pass `--show-values`.
  Required keys that aren't set are listed with `"source":"(not set)"`.
- `env get KEY [--env E] --json` → `{"key","env","value","type","source","secret"}`. For a secret without `--reveal`:
  `{"key","env","secret":true,"fingerprint":"hmac:…"}`.
- `env diff A B --json` → `{"a","b","locked":[reasons],"keys":[{"key","status","secret","a","b"}]}`.
  `status` is `added|removed|changed|same|unknown`; `unknown` means a secret that couldn't be decrypted.
  `a`/`b` are `null` for secrets.
- `env history [KEY] [--env E] --json` → array of events
  `{"ts","actor","source":"cli","action","env","message"?,"git_sha"?,"changes":[{"key","kind":"config|secret|flag","op","before","after"}]}`.
  For secrets, `before`/`after` are `{"fp":"hmac:…"}`.
- `env check [--env E] [--strict] [--no-decrypt] [--fail-on-stale] --json` →
  `{"ok","env","decrypted","errors":[{"code","key"?,"message"}],"warnings":[…]}`. Exits 1 when `errors` is non-empty.
  - Error codes: `missing`, `invalid`, `plaintext_secret`, `undeclared`, `integrity`, `secrets_invalid`,
    `not_initialized`, `stale_flag` (with `--fail-on-stale`).
  - Warning codes: `no_key`, `no_crypt`, `stale_flag`.
- `flag list [--env E] --json` →
  `{"env","flags":[{"name","state","variant","value","variants","type","env_var","source","description"}]}`.
  `source` is `env|base|local override`.
- `flag get NAME [--env E] --json` → one element of `flags`.
- `flag set [--env E | --local] --json [--] NAME VALUE` →
  `{"ok":true,"env","name","value","variant","before","local"}`. Errors: exit 1 and
  `{"error":"flag_set_failed","message"}` on stderr. Put `--` before NAME/VALUE when VALUE starts with `-`.

## Rollout object

Used by `status --json` (`services.<svc>.rollout`), `rollout status --json`
and the `rollout_state` stream. See [rollouts.md](rollouts.md).

```json
{
  "state": "paused",
  "strategy": "canary",
  "traffic_mechanism": "replicas",
  "step": 1, "total_steps": 4,
  "weight": 25, "effective_weight": 25,
  "started_at": "2026-11-28T14:30:00-05:00", "elapsed_seconds": 185,
  "preview_service": null,
  "next_gate": {"type": "manual", "next_weight": 50, "remaining_seconds": null},
  "versions": [
    {"role": "stable", "track": "stable", "deployment": "acme-api", "version": "v1.4.1",
     "image": "registry.acme.dev/api:v1.4.1", "revision": 13,
     "replicas": {"ready": 3, "desired": 3}, "weight": 75, "effective_weight": 75, "health": "healthy"},
    {"role": "canary", "track": "canary", "deployment": "acme-api-canary", "version": "v1.4.2",
     "image": "registry.acme.dev/api:v1.4.2", "revision": 2,
     "replicas": {"ready": 1, "desired": 1}, "weight": 25, "effective_weight": 25, "health": "healthy"}
  ],
  "last_analysis": {"status": "pass", "checked_at": "2026-11-28T14:32:55-05:00",
    "checks": [{"name": "pod_stability", "ok": true, "detail": "1/1 ready, restarts <= 0"},
               {"name": "health", "ok": true, "detail": "health.sh passed"}]}
}
```

- `state`: `progressing`, `paused` (canary manual step), `awaiting_promotion`
  (blue-green preview up), `degraded` (gate failed with `auto_rollback:
  false`). `rollout status` also returns `idle` objects (below).
- `strategy`: `blue-green`, `canary`, or `rolling` (a plain rolling update
  with several live ReplicaSets: `traffic_mechanism: "replicas"`,
  `step`/`total_steps`/`started_at`/`elapsed_seconds`/`next_gate`/`last_analysis`
  null).
- `weight`: target candidate weight; `effective_weight` (canary): the
  candidate's share of ready pods, which differs from the target with few
  replicas.
- `next_gate.type`: `manual` (run `promote`), `promotion` (blue-green),
  `timer` (`remaining_seconds` until the next step); null otherwise.
- `versions[].role`: `stable` (serving / old), `canary` (canary track),
  `candidate` (blue-green preview colour, or the newest ReplicaSet of a
  rolling update). Blue-green adds `track` `blue`/`green` and
  `weight`/`effective_weight` 100/0 from the Service selector. Rolling
  entries have `replicaset` instead of `deployment` and `track: "rs-<revision>"`.
- `versions[].health`: `healthy`, `progressing`, `scaled_down`.

Idle object (no rollout in progress):
`{"state": "idle", "strategy": "canary", "traffic_mechanism": "replicas",
"last_state": "complete", "versions": [...]}`. For non-k8s services
`versions` has one entry built from history (replicas/revision null).

## rollout status --json

```json
{"project": "acme-store", "checked_at": "2026-11-28T14:33:05-05:00",
 "services": {"api": {…rollout object or idle object…}, "worker": {…}}}
```

Without service names every service is listed. `--watch --json` prints one
line per service per poll instead, and ends when no rollout is in progress:

```json
{"event":"rollout_state","service":"api","checked_at":"2026-11-28T14:33:08-05:00","rollout":{…}}
```

Exit codes: 0, or 1 for an unknown service / missing jq
(`{"error":"unknown_service"|"missing_dependency",…}` on stderr).

## Rollout events

Emitted by `deploy --json` (blue-green/canary services), `promote --json`
and `abort --json`, and the rollback of a blue-green/canary service.

```json
{"event":"rollout_step","service":"api","strategy":"canary","step":2,"total_steps":4,"weight":25,"status":"active","version":"v1.4.2","stable_version":"v1.4.1","pause":"manual","elapsed_seconds":120}
{"event":"traffic_shift","service":"api","mechanism":"replicas","stable_version":"v1.4.1","candidate_version":"v1.4.2","stable_weight":75,"candidate_weight":25,"effective_candidate_weight":25,"preview_service":null}
{"event":"analysis","service":"api","step":2,"track":"canary","status":"pass","consecutive_failures":0,"max_failures":2,"checks":[{"name":"pod_stability","ok":true,"detail":"1/1 ready, restarts <= 0"},{"name":"health","ok":true,"detail":"health.sh passed"}]}
{"event":"promoted","service":"api","strategy":"canary","version":"v1.4.2","previous_version":"v1.4.1","image":"registry.acme.dev/api:v1.4.2","duration":240}
{"event":"aborted","service":"api","strategy":"canary","reason":"analysis_failed","detail":"health.sh exited 1","restored_version":"v1.4.1","aborted_version":"v1.4.2","duration":85}
```

- `rollout_step.status`: `starting` (step 0, before the hook), `active`,
  `paused`, `awaiting_promotion`. `pause`: seconds, `"manual"`, or null.
- `traffic_shift`: blue-green switches are 0/100 (or 100/0 when switching
  back); canary carries the target and the effective weight.
- `analysis.status`: `pass` / `fail`.
- `aborted.reason`: `user_abort`, `analysis_failed`, `health_failed`
  (candidate never became ready, e.g. CrashLoopBackOff), `deploy_failed`
  (hook failed), `interrupted` (Ctrl+C / SIGTERM; followed by `cancelled` and
  exit 130).

## promote \<service\> --json / abort \<service\> --json

```bash
muster promote api --json [--to 50 | --full]
muster abort api --json
```

NDJSON rollout events, then a final line:

```json
{"event":"done","service":"api","action":"promote","status":"paused","rollout_state":"paused","exit_code":0}
```

`status`: `promoted` (100% reached), `paused`, `aborted`, `degraded`,
`failed`. No rollout in progress → exit 1 with
`{"error":"no_rollout","message":…}` on stderr; also `unknown_service`,
`not_kubernetes`, `missing_dependency`. `--json` implies `--yes` (no prompt).
Deploy scope (`MUSTER_TOKEN`). The deploy lock is held while it runs.

`rollback <service> --json` on a service with a rollout in progress aborts
it; on a completed blue-green it switches the Service back. Both stream
`start` (`action: "rollback"`, `strategy`, `mode`: `abort`/`bg`), rollout
events, `done` (`status`, `rollout_state`) and the usual rollback `summary`.

## Other documents

- `group list --json`: `{"<group>": {"name", "project_count"}}`
- `group status <group> --json`: `{"group", "projects": [{"name", "type", "status"}]}`
- `projects --json`: registered projects; `projects --prune --json`: `{"pruned": N}`
- `verify --json`: `{"result": "pass"|"fail"|"no_manifest", "mode": "quick"|"full", …}` — not token-gated.
- `explain --json [service | --log FILE]` (not token-gated, exit 0):
  `{"service","action","exit_code","log","when","matched","hint","hints":[…]}` — `hint` is the
  [hint](#hint) object or `null`. With nothing to explain the document is
  `{"service","matched":false,"reason","hint":null,"hints":[]}`, where `reason` is `no_failure`
  (no service named and no failed deploy recorded, or the last one was followed by a successful
  deploy) or `no_logs` (the named service has no logs).

## Not in the API yet

Tracked in muster-tui's `docs/ENGINE-GAPS.md`: health latency and error detail in
`status`, `machine` on `fleet deploy --json` events,
`cloud agents --json`, `doctor --fix --json` change reports, settings /
config validation as JSON, and a TUI pairing command.
