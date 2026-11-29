# Muster — LLM Guide

> Universal deploy framework. Pure bash (3.2+), only jq + curl required, modular TUI.

## Quick Reference

```bash
muster setup       # interactive setup wizard (creates muster.json + hooks)
muster init        # alias for muster setup
muster setup --scan                  # non-interactive: auto-detect everything
muster setup --services api,redis    # non-interactive: explicit services
muster setup --force --scan          # start over (edited hooks backed up first)
muster setup --update --scan         # re-run: add new services, keep edits
muster setup --help                  # show all setup flags
muster setup --scan --dry-run --json # preview what setup would configure (writes nothing)
muster             # dashboard (live health + action menu + installed skills)
muster deploy      # deploy all (interactive: pick "All" or "Select services")
muster deploy api  # deploy one service
muster deploy svc1 svc2          # deploy multiple specific services
muster deploy --yes [svcs...]    # approve changed/unapproved hooks without prompting (CI)
muster deploy --dry-run        # preview deploy plan without executing
muster deploy --dry-run api    # dry-run a single service
muster deploy --json --stop-on-failure   # stop at first failure, rest reported not_run
muster deploy --from web       # resume from web in deploy order
muster deploy --no-preflight   # skip pre-deploy checks
muster deploy api --strategy canary   # blue-green/canary/rolling for this run (k8s)
muster deploy api --version v1.4.2    # version label (MUSTER_DEPLOY_VERSION); default tag/SHA
muster deploy api --no-wait --json    # start a rollout, stop at the first step (paused, exit 0)
muster rollout status [svc] [--watch] [--json]  # versions, replicas, traffic share, step/next gate
muster promote <svc> [--to N|--full] [--yes] [--json]  # continue a paused rollout
muster abort <svc> [--yes] [--json]   # 100% traffic back to stable, candidate to 0
muster setup --update --strategy api=canary  # switch a service's strategy + regenerate hooks
muster setup --cmd web="python3 app.py"     # dev/bare start command ("start" in muster.json → MUSTER_START_CMD)
muster setup --deploy-cmd api="./k8s-deploy.sh api"  # deploy.sh runs your script ("deploy_cmd" → MUSTER_DEPLOY_CMD); health/rollback/logs stay the stack's
muster explain                 # explain the last failure (offline rules engine)
muster explain api             # explain a service's newest log
muster explain --log FILE      # explain any log (works outside a project)
muster explain --json          # machine-readable (muster-tui)
muster explain --fix [--yes]   # explain, then run the suggested fix
muster dev         # deploy + watch health every 5s (Ctrl+C to cleanup)
muster status      # health check all services
muster logs <svc>  # stream logs for a service
muster logs <svc> --tail 200   # last N lines and exit (--follow to keep going, --json for events)
muster rollback <svc>  # rollback a service (interactive picker if no arg; --json streams events)
muster hooks approve [svc] [--yes]  # approve hooks on this machine (~/.muster/trust/)
muster restart <svc>   # restart without redeploying (restart.sh / kubectl / compose / docker, else redeploy)
muster hooks status --json     # per-file hook approval state
muster hooks approve --yes [svc] --json  # approve pending hooks without a prompt
muster history     # show deploy/rollback event log
muster insights [svc] [--days N]   # deploy times, trends, phase breakdown, ranked speed-ups
muster insights --json         # machine-readable (muster-tui, dashboard)
muster insights --fix [--yes]  # apply safe fixes (missing .dockerignore entries)
muster history --all           # show full history (not just recent)
muster history api             # show history for one service
muster doctor      # run project diagnostics (8 categories, + environment with muster env)
muster doctor --fix            # safe fixes auto (permissions, stale PIDs/locks, old logs, .dockerignore); others ask
muster doctor --fix --yes      # run every available fix without asking
muster cleanup     # clean stuck processes + old logs
muster settings    # project settings + global muster settings
muster settings --global                  # dump global settings as JSON
muster settings --global color_mode never # set a global setting
muster uninstall   # remove muster from project
muster verify      # full file integrity check
muster verify --quick          # signature-only check
muster verify --json           # machine-readable output
muster --no-verify             # bypass startup integrity check
muster cloud login             # sign in to Fleet Cloud (device flow)
muster cloud status            # show Fleet Cloud login & relay status
muster cloud logout            # clear Fleet Cloud credentials
muster cloud login --qr        # also print a QR of the login URL (if qrencode is installed)
muster cloud connect           # pair this server: install muster-agent, code + QR, offer a service
muster cloud activity [--json] [--limit N]  # recent deploy activity reported to your Fleet Cloud account
muster cloud notify test [--json]           # Muster Pro: send a test alert to your alert channels
muster settings --global cloud.activity off # stop reporting deploy activity (or MUSTER_CLOUD_ACTIVITY=0)
muster ask [question]          # Muster Assistant (Fleet Cloud): explain failures, propose approved actions
muster ask --json              # NDJSON events for muster-tui; approvals via stdin
muster ask --server <name> [q] # ask about a fleet server (works anywhere; tools run on that server)
muster ask --provider anthropic|openai|ollama [--model M] [q]   # your own AI (no login; ollama = offline)
muster ask --provider openai-compatible --base-url URL --model M  # OpenRouter, LM Studio, vLLM, Groq…
muster settings --global ai.provider P / ai.model M / ai.base_url U   # make BYO the default (off = hosted)
muster settings --global ai.api_key set   # key → keychain (prompt or stdin; never argv/settings.json)
muster fleet init              # create fleet config (~/.muster/fleets/)
muster fleet add <name> user@host  # add machine (--mode, --transport, --port, --path, --key)
muster fleet remove <name>     # remove machine
muster fleet group <name> <machines...>  # create machine group
muster fleet ungroup <name>    # remove group
muster fleet list              # show machines and groups
muster fleet test [target]     # test SSH/cloud connectivity (--json: per-server ok/latency)
muster fleet deploy [target]   # deploy to machines (--parallel, --dry-run, --json)
muster fleet status [target]   # check health across fleet
muster fleet rollback [target] # rollback across fleet (--service, --parallel)
muster fleet logs <server> <svc> [--tail N] [--json]  # last N log lines from a server (no --follow)
muster fleet restart <server> [svcs...] [--yes] [--json]  # restart services on a server
muster fleet history <server> [svc] [--all] [--json]      # deploy history of a muster-mode server
muster fleet sync [target]     # sync project files to fleet
muster fleet pair <name> --token <t>  # manual auth pairing
muster group create <name>     # create project group
muster group add <name> <project> <path>  # add project to group
muster group deploy <name>     # deploy all projects in group
muster mcp install claude|claude-desktop|cursor|vscode [--allow-actions] [--write [--yes]]  # MCP client config
muster mcp doctor [--json]     # start the MCP server, check handshake + tools
muster mcp serve [flags]       # = muster-mcp [--project DIR] [--allow-actions] (stdio MCP server)
muster ci init github [--yes]  # write .github/workflows/muster-deploy.yml (PR dry run, deploy on main, environment, concurrency)
muster ci init gitlab [--yes]  # write .gitlab-ci.yml
muster ci env [--json]         # secrets / env vars a CI deploy needs
muster ci run deploy [--services "a b"] [--dry-run] [--approve-hooks] [--explain-on-failure]  # CI engine: grouped logs, GITHUB_OUTPUT, step summary, annotations
muster env init [--from .env]  # config + encrypted secrets in .muster/env (schema: muster.env.schema.json)
muster env set KEY[=VALUE]     # omit =VALUE → hidden prompt; secrets encrypted via muster-crypt
muster env get KEY [--reveal]  # secrets masked as ‹secret:fp› unless --reveal
muster env list|diff A B|history|edit|pull|example [--json]
muster env check [--env E] [--strict] [--json]  # CI gate: required keys, types, MAC
muster env codegen ts|py|go|all [--check]       # zero-dependency typed readers
muster env keygen [--ci NAME --envs a,b]        # your key / a CI key (MUSTER_ENV_KEY)
muster env recipient list|add|remove|sync       # who can decrypt which env (remove rotates)
muster env guard install       # pre-commit hook blocking plaintext secrets
muster run [--env E] -- <cmd>  # run with env injected (exec, nothing on disk)
muster flag set NAME on|off|VALUE [--env E] [--local]  # flagd-format flags → MUSTER_FLAG_*
muster flag list|get|toggle|unset|reset --local
muster skill add <url>  # install a skill addon
muster skill list       # list installed skills
muster skill remove <n> # remove a skill
muster help <command>         # = muster <command> --help
muster completion bash|zsh|fish  # shell completion (commands, flags, services, fleet servers, envs)
muster completion --list services|servers|flags <cmd>|subcommands <cmd>|envs  # what the scripts query at TAB time
muster --minimal              # plain text dashboard (no TUI, for scripts/CI)
muster --minimal doctor       # PASS/WARN/FAIL plain text output
muster --minimal deploy api   # build context warnings as stderr comments
```

## Project Structure

```
muster/
├── bin/muster                     ← entry point (routes commands, startup integrity check)
├── bin/muster-mcp                 ← MCP server (stdio; 2026-07-28 + initialize-era; tools call `muster … --json`)
├── action.yml + action/           ← GitHub Action (uses: Muster-dev/muster@v0): install.sh, install-tunnel.sh, setup-ssh.sh, run.sh (→ muster ci run), cleanup.sh
├── lib/core/                      ← config, colors, logger (symbols, try_hint, next_hints), platform, utils, engine (JSON helpers), scanner, credentials, remote, k8s_diag, updater, build_context, fleet, cloud, groups, app_verify, payload_sign, trust, hook_security, relay_guard, redact, assistant (+assistant_prompt.md, assistant_tools.json), ai_provider, hints, preflight, suggest, nextstep, setup_txn, ci, env_store, rollout (+rollout_k8s), activity, perf, insights
├── lib/tui/                       ← menu, checklist, spinner, progress, streambox, dashboard, order
├── lib/commands/                  ← completion (bash/zsh/fish + --list), mcp (install/doctor/serve), setup (+setup_scan, setup_strategy), deploy, rollout (status/promote/abort), dev, status, logs (+logs_api), rollback (+rollback_json), restart, history, insights, doctor, cleanup, settings, uninstall, fleet, fleet_deploy, fleet_sync, fleet_agent, fleet_remote (test --json/logs/restart/history), group, verify, auth, trust, hooks (+hooks_api), diff, addon, projects, ask (+ask_byo), cloud, explain, ci, env (+env_guard, env_codegen; also `muster run`), flag
├── lib/agent/muster-agent.sh     ← standalone fleet monitoring daemon (no lib dependencies)
├── lib/skills/manager.sh          ← skill lifecycle (reads name from skill.json)
├── templates/deploy.example.json  ← example config
├── templates/hooks/               ← stack-specific hook templates (k8s, compose, docker, bare, dev)
│   ├── k8s/{blue-green,canary}/   ← strategy variants (target $MUSTER_TARGET_DEPLOYMENT, no manifest apply)
│   ├── {k8s,compose,docker}/infra/ ← infrastructure service variants (pull-only, no build)
│   └── dev/                       ← local dev stack (PID-managed processes, docker compose infra)
├── docs/mcp.md                    ← MCP server: client setup, tools/resources/prompts, security model
├── docs/ci.md                     ← GitHub Actions / GitLab / generic CI guide
├── docs/env.md                    ← muster env / run / flag: quickstart, security model, roadmap
├── docs/ENGINE-API.md             ← --json contract (every command/event shape; muster-tui relies on it)
├── docs/cloud-activity.md         ← deploy activity reporting to Fleet Cloud: what's sent, privacy, controls, HTTP contract
├── docs/rollouts.md               ← blue-green / canary / version visibility (config, commands, k8s mechanics)
├── docs/insights.md               ← deploy timing, analytics, speed-up rules
├── docs/troubleshooting.md        ← generated from the rule table (make docs)
├── docs/fleet/fleet.md            ← fleet deployment guide
├── docs/skills/skills.md          ← skill authoring guide
├── FLEET.md                       ← fleet & cloud overview
└── install.sh                     ← installer (fetches from releases, generates integrity manifest)
```

## Per-Project Structure (generated by setup)

```
your-project/
├── muster.json        ← config: services, health checks, deploy order
├── muster.env.schema.json ← (optional, muster env) typed keys + flags
├── .env               ← (optional) auto-loaded env vars for deploys
├── .musterignore      ← (optional) patterns to exclude from scanning
└── .muster/
    ├── hooks/<svc>/   ← deploy.sh, health.sh, rollback.sh, logs.sh, cleanup.sh
    ├── logs/          ← deploy logs (gitignored); .last_failure feeds explain/Next step
    ├── env/           ← (muster env) <env>.config/.secrets/.flags.json, recipients.json, history.jsonl
    ├── runtime/       ← generated, gitignored (flags.<env>.json for MUSTER_FLAGS_FILE)
    ├── .template_hashes ← checksums of generated hooks (edit detection on re-run)
    ├── .menu_state    ← remembered picker choices
    └── pids/          ← PID files for dev stack (gitignored)
```

## Global Settings (~/.muster/settings.json)

| Setting | Default | Description |
|---------|---------|-------------|
| `color_mode` | `auto` | Color output: `auto`/`always`/`never` |
| `log_color_mode` | `auto` | Streamed deploy log colors: `auto`/`raw`/`none` |
| `log_retention_days` | `7` | Days to keep deploy logs |
| `default_stack` | `bare` | Default stack for setup (`bare`/`docker`/`compose`/`k8s`) |
| `default_health_timeout` | `10` | Health check timeout (seconds) |
| `scanner_exclude` | `[]` | Global patterns to exclude from scanning |
| `update_check` | `on` | Check for updates (`on`/`off`) |
| `update_mode` | `release` | Update channel: `release` or `source` (main branch) |
| `tui_mode` | `go` | Dashboard TUI backend: `go` (uses `muster-tui` if installed) or `bash` |
| `minimal` | `false` | Always use plain-text minimal mode (`true`/`false`) |
| `machine_role` | `""` | Machine role chosen during setup (`local`/`control`/`target`/`both`) |
| `deploy_name` | `""` | Custom deployer identity for locks/history (falls back to git `user.name` / `whoami`) |
| `service_lock_timeout` | `1800` | Stale timeout in seconds for fleet service locks (`60`–`86400`) |
| `signing` | `off` | Sign pushed fleet hook payloads (`on`/`off`) |
| `require_signing` | `off` | Require signed payloads in relay guard (`on`/`off`) |
| `hook_security` | `on` | Per-machine hook approval & dangerous-command gate (`on`/`off`) |
| `deploy_password_hash` | `""` | SHA-256 hash of optional deploy password (set via `muster settings --global deploy_password <pw\|off>`) |
| `assistant` | `on` | Muster Assistant on this machine (`on`/`off`, kill switch for `muster ask`) |
| `cloud.activity` | `on` | Report deploy activity to Fleet Cloud when signed in (`on`/`off`; docs/cloud-activity.md) |
| `ai.*` | `{}` | Bring-your-own AI for `muster ask`: `ai.provider` (`anthropic`/`openai`/`openai-compatible`/`ollama`; `off` = hosted), `ai.model`, `ai.base_url`, `ai.max_turns`, `ai.max_tokens`, `ai.effort`; `ai.api_key set|off` stores the key in the keychain (never here) |
| `cloud.*` | `{}` | Fleet Cloud metadata (`cloud.relay`, `cloud.org_id`, `cloud.token_ref`, `cloud.token_id`, `cloud.name`); managed by `muster cloud login` / `logout` (token stored in OS keychain or `~/.muster/tokens/cloud.json`) |

Edit via `muster settings` (TUI) or `muster settings --global <key> <value>` (scripted).

## Hook Approvals, Exit Codes & Cancel Behaviour

**Per-machine hook approvals (`~/.muster/trust/`):** Hook approvals are stored per machine under `~/.muster/trust/<sha256-of-project-path>/` (`hooks.manifest`, HMAC signature `hooks.manifest.sig`, and approved file copies for diffs) — never committed to the repo. Before running deploy or rollback hooks, muster verifies the manifest signature and file hashes. Unapproved or modified hooks block execution until approved:
- Interactive (TTY): `muster deploy` / `muster rollback` offers to inspect the diff and approve, or run `muster hooks approve [service]` (shows pending files/diffs and prompts `[y/N]`).
- Non-interactive (CI/scripts): pass `--yes` (`muster hooks approve --yes`, `muster deploy --yes`, `muster rollback --yes`) or set `MUSTER_APPROVE_HOOKS=1`.

**Exit codes:**
- `0` — success (all selected services deployed/rolled back and passed health checks)
- `1` — failure (a hook past `deploy_timeout` too: the hook itself exits 124, recorded as `exit_code`/`status: timeout`), abort, missing/invalid config, lock conflict, or unapproved hooks
- `130` — cancelled via Ctrl+C (`SIGINT`) or `SIGTERM`

**Ctrl+C / Cancel behaviour:** Pressing Ctrl+C (or sending `SIGTERM`) during `muster deploy` stops the active hook and its entire child process tree (including when wrapped by GNU `timeout`/`gtimeout`), releases both the project deploy lock and any per-service locks, logs a `cancelled` event in `.muster/logs/deploy-events.log`, emits `{"event":"cancelled"}` in `--json` mode, and exits `130`.

## Config (muster.json)

`muster setup` writes `muster.json`; an existing `deploy.json` is still read as a legacy fallback (`find_config` in lib/core/utils.sh).

Service keys map to hook directories. Health types: `http`, `tcp`, `command`; disabled via `"enabled": false`. `deploy_order` controls sequencing (infra services auto-sorted first when no explicit `--order`). `skip_deploy: true` excludes a service from `muster deploy` (auto-set for file-detected services not found as k8s deployments). Credential modes: `off`, `save` (keychain), `session` (memory), `always` (prompt every time) — never stored in config or git. Service keys with hyphens work (jq bracket notation via `_jq_quote()`).

K8s config: per-service `"k8s": {"deployment": "waity-api", "namespace": "waity"}`. Hooks read `MUSTER_K8S_DEPLOYMENT`, `MUSTER_K8S_NAMESPACE`, `MUSTER_K8S_SERVICE` env vars at runtime (exported by deploy/status/rollback commands from muster.json). `MUSTER_K8S_SERVICE` auto-converts underscores to hyphens (e.g., service key `api_v1` → `MUSTER_K8S_SERVICE=api-v1`) since k8s doesn't allow underscores in resource names. Change deployment name in config, all hooks update automatically. Optional `"deploy_timeout": 300` per-service (default 120) → exported as `MUSTER_DEPLOY_TIMEOUT` to every stack's hooks (when set), used in k8s templates. Optional `"deploy_mode"` per-service → exported as `MUSTER_DEPLOY_MODE`. Optional `"start"` per-service (dev/bare start command, `muster setup --cmd svc="…"`) → always exported as `MUSTER_START_CMD` (empty when unset, so it never leaks between services); dev/bare hooks use `${MUSTER_START_CMD:-<generated default>}`. Optional `"deploy_cmd"` per-service (`muster setup --deploy-cmd svc="…"`, one line ≤ 1024 chars, same check as `--cmd`) → always exported as `MUSTER_DEPLOY_CMD`; `templates/hooks/deploy-cmd.sh` (`_setup_write_deploy_cmd_hook`) replaces deploy.sh and `exec bash -c`s it. The scanner fills `_SCAN_DEPLOY_SCRIPTS` (deploy.sh, *-deploy.sh, deploy/*.sh, Makefile/justfile `deploy`): the wizard offers them, `--scan` only suggests. Hooks run from the project root with `MUSTER_PROJECT_DIR` exported (`_hook_enter_root` in `_run_hook`/`_run_hook_with_timeout`; remote: the remote project_dir).

Kubeconfig: optional `"k8s": {"kubeconfig": "~/.kube/config"}` per service or top level (service wins; `~` expanded; `k8s_kubeconfig_for_service` / `k8s_kubeconfig_raw` in lib/core/config.sh). `k8s_env_for_service` exports it as `KUBECONFIG` (remote: as written, `_env_export_line` lets the remote shell expand `~/`; unconfigured services in a project that sets one get the user's original `$KUBECONFIG` back, `_hook_env_unset` restores it). muster's own kubectl calls use it too: `k8s_kc_run svc cmd…` (status, doctor, scanner), `_RO_KC` in `_ro_kc`, `_diag_run_kubectl`, preflight (one pass per kubeconfig), `_engine_run_script` (exports its env lines). Without config the inherited `KUBECONFIG` applies. `logs --tail` on k8s runs a user-written/edited `logs.sh` (not an unedited generated one, checked via `.muster/.template_hashes`) before kubectl.

K8s infra services use `kubectl rollout restart` (not `kubectl set image`) — they deploy whatever image version is in the YAML manifest, avoiding accidental `:latest` pulls.

Remote deployment: per-service `"remote": {"enabled": true, "host": "...", "user": "...", "port": 22, "identity_file": "~/.ssh/key", "project_dir": "/opt/app"}`. Hooks are piped via `ssh user@host "bash -s"` with credential + k8s env vars exported remotely.

Git pull: per-service `"git_pull": {"enabled": true, "remote": "origin", "branch": "main"}`. Runs `git pull <remote> <branch>` automatically before the deploy hook. For remote deploys, runs via SSH on the target machine. Defaults: remote=origin, branch=main. Configurable via `muster setup --git-pull svc[=remote:branch]` or `muster settings`.

.env auto-loading: `_load_env_file` in `lib/core/utils.sh` reads `.env` from the project root before deploy/rollback/dev. Exports `KEY=VALUE` pairs without overriding existing env vars. `_unload_env_file` cleans up after.

## Setup Wizard

**Interactive (no flags):** Scan-first TUI wizard. Detects project files (including subdirectories: `docker/`, `k8s/`, `deploy/`, `infra/`), identifies stack and services. User confirms/overrides, sets deploy order, configures health + credentials per service. Falls back to manual questions if nothing detected. Warns if muster.json already exists. Requires a TTY — errors cleanly if stdin is not interactive.

**Non-interactive (flags):** `muster setup --scan` or `muster setup --services api,redis --stack k8s`. Flags: `--path/-p`, `--scan`, `--stack/-s`, `--services`, `--order`, `--health` (repeatable), `--creds` (repeatable), `--remote` (repeatable, `svc=user@host[:port][:path]`), `--git-pull` (repeatable, `svc[=remote:branch]`), `--namespace`, `--name/-n`, `--force/-f` (overwrite existing config). See `muster setup --help`.

Both modes generate real hooks from stack templates. Infrastructure services (redis, postgres, etc.) get pull-only templates (no docker build). Scanner uses `.musterignore` and auto-skips `archived/deprecated/old/backup` directories.

**K8s live introspection:** When stack is k8s, `scan_k8s_cluster()` queries `kubectl get deployments -n <ns> -o json` to auto-detect real deployment names, container ports, and liveness/readiness probes. Strips common project prefix from names (e.g., `waity-api` → `api`). Deployments with probes get auto-configured health checks. Deployments with no probe and no port get `kubectl rollout status` as health fallback. Services detected from files but not found as k8s deployments get `skip_deploy: true`. Deploy order auto-sorts infra services (redis, postgres, etc.) before app services. Graceful degradation: no kubectl → skip, cluster unreachable → warn and skip.

## Deploy Failure Handling

Deploy and rollback failures show interactive recovery menus instead of aborting:

**Deploy failure:** Shows last 5 log lines → k8s diagnostics (if applicable) → fires skill hooks immediately with `MUSTER_DEPLOY_STATUS=failed` (so notifications like Discord go out before the user responds) → menu: Retry / Rollback / Skip and continue / Abort. Retry loops the same service with a fresh log file. The entire deploy execution is wrapped in a `while true` retry loop in `lib/commands/deploy.sh`.

**Rollback failure:** Same pattern → menu: Retry / Force cleanup and retry / Abort. "Force cleanup" runs the cleanup hook first, then retries rollback.

**K8s diagnostics** (`lib/core/k8s_diag.sh`): Auto-runs after deploy/rollback failure for k8s services. Inspects deployment → finds new ReplicaSet → finds failing pod → describes pod + gets logs. Matches 11 known error patterns (ImagePullBackOff, ErrImagePull, ErrImageNeverPull, InvalidImageName, OOMKilled, CrashLoopBackOff, CreateContainerConfigError, RunContainerError, Unschedulable, missing secrets, missing PVCs, version mismatch). Shows pod status line after diagnostics. Handles both local and remote kubectl via `_diag_run_kubectl`. Silently skips for non-k8s services.

**K8s smart rollout wait** (`_k8s_smart_wait()` in k8s deploy templates): Replaces bare `kubectl rollout status --timeout`. Starts rollout in background, polls pod status every 5s, prints progress (`"2/3 pods ready (15s)"`), and detects terminal errors immediately (ErrImageNeverPull, ImagePullBackOff, CrashLoopBackOff, OOMKilled, CreateContainerConfigError, RunContainerError, InvalidImageName). On terminal error: prints error, shows pod events/logs, kills rollout wait, exits non-zero. Uses deployment's label selector for pod matching.

**Dashboard** (`lib/tui/dashboard.sh`): Services panel auto-refreshes every 20s via `MENU_TIMEOUT=20` in menu.sh. Health check results are cached persistently in `~/.muster/.health_cache/` (not temp dir) so status survives across renders. Build context overlap detection runs on each refresh (cache-based — only re-scans when muster.json or .dockerignore changes). Shows warning banner and badges the Doctor menu item with `!` when issues found. Service lines show a live blue-green/canary rollout from `.muster/logs/.rollouts/<svc>.json`. Conditional actions: Rollouts (progressive strategy configured or a rollout live), Env & flags (`.muster/env` exists), Ask the assistant (`_assistant_available`; this project or a fleet server). `More…` holds History, Cleanup, Integrations (ci init, mcp install, env init, cloud connect, completion), Skill Marketplace and Home so the menu fits 24 rows. The skills registry refresh runs in the background (5s timeout). `--minimal` mode outputs plain text service status and exits.

**Interactive service selection:** `muster deploy` with >1 service in a TTY shows "All services" / "Select services" menu. "Select services" opens a checklist (`lib/tui/checklist.sh`). Non-interactive (scripts, CI) deploys all as before.

## Rollouts (blue-green / canary)

Per-service `"strategy"` in muster.json (`rolling` default, `blue-green`, `canary`; string shorthand allowed), validated by `_config_validate_strategies` (lib/core/config.sh). Phase 1 = Kubernetes only: `traffic` `service-selector` (blue-green) / `replicas` (canary); `gateway-api`, `ingress-nginx` and Docker proxies are reserved names that error. Hooks still build and point `$MUSTER_TARGET_DEPLOYMENT` (also exported as `MUSTER_K8S_DEPLOYMENT`) at `$MUSTER_IMAGE_TAG` (k8s templates; the docker template reads `IMAGE_TAG`); the engine (`lib/core/rollout.sh` config/version/render, `lib/core/rollout_k8s.sh` kubectl flows) scales the candidate, runs gates (`pod_stability`, `health.sh`), shifts traffic, and keeps state in `ConfigMap/muster-rollout-<deployment>`. Blue-green adopts `<deploy>` as `<deploy>-blue` on first deploy and swaps the Service selector `muster.dev/track`; canary scales `<deploy>-canary` vs `<deploy>` (target + effective weight). `deploy.sh` hands progressive services to `_deploy_rollout_one` → `_rollout_deploy` with the `_deploy_rollout_hook` callback. Paused rollouts exit 0 with result `paused`; `muster promote|abort` (lib/commands/rollout.sh) continue them; `muster rollback` aborts a live rollout or flips a completed blue-green back (`_rollout_rollback_mode`). Ctrl+C: the trap only sets `_MUSTER_CANCELLED`; `_ro_interrupted` checkpoints restore stable, emit `cancelled`, exit 130. `status --json` gains `version`/`image`/`revision`/`strategy`/`rollout` (`_rollout_snapshot`, also every live ReplicaSet for rolling). Tests: `tests/test_rollouts.sh` with `_mock_kube_cluster` (stateful fake kubectl in tests/mock_helpers.sh). Docs: docs/rollouts.md.

## Rules Engine, Preflight & Explain

`lib/core/hints.sh` is an offline, deterministic table of failure rules (`_hr id 'ERE' 'title' 'try'`). Rules are matched against the last 300 log lines, the exit code (124 → `deploy_timeout`; with no log clue, 126/127/137) and the environment. The first match is the "likely cause", so specific rules come before generic ones. An optional `_hint_enrich_<id>` function refines the text and can attach `HINT_FIX_CMD`/`HINT_FIX_LABEL`. Fix commands are built only from validated values, and they run only after confirmation (`hints_run_fix`). Built-in fixes are `_hints_fix_*` functions that edit muster.json. `ssh_host_key` never gets a fix.

- Deploy/rollback failure: `hints_show_for_failure svc log rc` prints **Likely cause / Try** after `k8s_diagnose_failure` and records `.muster/logs/.last_failure`. The menu gets `Fix: <label>` when `HINT_FIX_CMD` is set. `--json` emits `{"event":"hint"}`.
- Health failure: `hints_health svc` probes the check (wrong port via the service's PID file, refused, timeout, 5xx, 4xx).
- `muster explain` (`lib/commands/explain.sh`) and `muster status` use the same engine.
- Preflight (`lib/core/preflight.sh`, `_preflight [--no-prompt] dir svc...`) runs these checks: tools/daemon, kube context/namespace/prod-context, disk, ports (dev/bare), hooks, env refs, git, stale locks, SSH. Blocking problems get Fix it / Continue anyway / Abort in a TTY, and exit 1 without one. `--no-preflight` skips them. Clean results are cached `MUSTER_PREFLIGHT_TTL` (60s) in `.muster/.preflight_ok`.
- Doctor reuses the preflight checks (Deploy Readiness) and groups its output as **Needs attention / Fine**. `--fix` applies safe fixes and asks before the rest.
- Adding a rule: add `_hr …` in the right priority spot and a fixture `tests/fixtures/hints/<id>__<name>.log`, then run `make docs`. `tests/test_hints.sh` checks every rule has a docs section.

## Deploy Insights

`lib/core/perf.sh` times each service deploy (`_perf_svc_begin`, `_perf_start/_perf_stop PREFLIGHT|GIT|HOOK|HEALTH|ROLLOUT`, `_perf_scan_log` parses build/cache/pull signals from the hook log, `_perf_ro_step` is called from `_ro_ev_step`). `_history_log_event` appends `_perf_event_json` (run_id, duration, exit_code, health, failed_phase, phases, cache, rollout_steps) to `deploy` events while `_PERF_ON` — additive fields, documented in docs/ENGINE-API.md "Deploy timing fields". Rolling deploys write the ok event after the health check (`_deploy_ok_event`, before any menu). `lib/core/insights.sh`: rule table `_ir id title`, facts (`_insights_facts`: Dockerfile COPY-before-install, .dockerignore, build_context overlaps, muster.json), one jq program `_INSIGHTS_JQ` (single-quoted: no apostrophes) → stats + ranked suggestions; `_insights_trend_alert` feeds Next step (kind `perf`, action `Insights`, cached in `.muster/logs/.insights_alert`). `lib/commands/insights.sh` renders (80 cols, UTF-8/ASCII glyphs, `--minimal` plain) and runs `--fix`. Doctor has a Performance category. Adding a rule: `_ir`, `rules()` in the jq, a `### id` section in docs/insights.md, a case in tests/test_insights.sh.

## CLI Ergonomics

- Output style (`lib/core/logger.sh`): `ok` ✓, `err` ✗, `warn` !, `info`/`log` ›, bullets •; `SYM_*` hold them (ASCII fallback for non-UTF-8 locales or `MUSTER_ASCII=1`). Under an error, `try_hint "muster …"` prints `    Try: …`. After a success, `next_hints cmd desc [cmd desc …]` prints an aligned `Next:` block (`"@Title" ""` starts another section). Missing tools: `_need_cmd tool [why]` (utils.sh) prints one `Install:` line from `_install_hint`. List membership: `_in_list word "$list"` (no `| grep -q`, which can SIGPIPE under pipefail).
- Errors (`lib/core/suggest.sh`): `_unknown_flag "$1" <command words>` (candidates read from that command's `--help`, so document new flags there), `_unknown_command <scope> "$word" sub1 sub2 …`, `_unknown_service name`, `_unknown_server name ["server or group"]`. Every one prints did-you-mean + a `Try:` line and returns 1.
- Help: every routed command must answer `--help` with a `Usage:` line, exit 0, without a project, within 80 columns; `muster --help` must list it under a section. `tests/test_cli_help.sh` enforces all of this, plus completion.
- Did-you-mean (`lib/core/suggest.sh`) uses edit distance or a unique prefix. It covers commands (read from bin/muster's router, so new commands are picked up automatically), subcommands, flags, service names and fleet servers.
- Dashboard **Next step** (`lib/core/nextstep.sh`, `_next_step dir`) picks one suggestion: a recent unfixed failure (Explain), a paused/awaiting/degraded rollout (promote or abort; read from the local mirror `.muster/logs/.rollouts/<svc>.json` that `_ro_mirror` in rollout_k8s.sh keeps), hooks needing approval, a stale lock (Doctor --fix), a service whose deploys got 30%+ slower this week (Insights), a failing `env check` (Fix env; `lib/core/env_check.sh`, `--no-decrypt`, cached in `.muster/logs/.env_check.<env>.json` until a store file changes), no deploys yet (Deploy), or an available update. It also sets `NEXT_STEP_SERVICE`/`NEXT_STEP_CMD`. Its action goes first in the menu, so Enter runs it. Doctor adds an Environment category (full `env check`) when a store exists.
- `menu_select` reads optional `MENU_REMEMBER=<key>` (per-project `.muster/.menu_state`) and `MENU_NONTTY_HINT`. It shows an empty state for zero options and truncates labels to the terminal width.
- Rollback from the picker and `muster cleanup` (`--yes` skips it) confirm first and say what will run.

## Setup Transactions

`lib/core/setup_txn.sh`: `_setup_txn_begin` creates `.muster-setup.XXXXXX` inside the project, and generation writes to `$_SETUP_TXN_CONFIG`/`$_SETUP_TXN_MUSTER`. `_setup_txn_commit` then merges everything into place. `_SETUP_TXN_MODE=update` merges muster.json (existing entries win) and keeps edited hooks. `fresh` backs edited hooks up. Ctrl+C before the commit removes the staging dir and exits 130. `MUSTER_TEST_SETUP_INTERRUPT=<checkpoint>` simulates that in tests. `_setup_dedupe_services` sanitizes keys and resolves collisions. `_setup_check_tools`, `_setup_verify_health` and `_setup_read_port` handle the "smart" prompts.

## Build Context Overlap Detection

`lib/core/build_context.sh` detects when one service's Docker build context (usually `.`) contains another service's directory in a monorepo. This causes cache invalidation, bloated contexts, and potential secret leakage.

**Detection flow:** Scan deploy hooks for `docker build` commands → extract context paths → compare pairwise for containment → check `.dockerignore` for exclusions → write results to cache.

**Cache:** `~/.muster/.build_context_cache`. Format: `parent_svc|child_svc|parent_context|child_dir` (one line per issue). Invalidated when muster.json or .dockerignore mtime changes.

**Integration points:**

| Where | Behavior |
|-------|----------|
| Dashboard (every refresh) | Run detection if cache stale, show warning banner + Doctor `!` badge |
| Deploy (before first build) | Read cache, show yellow warning line |
| Doctor (Storage & Maintenance) | Run fresh detection, show detailed diagnostics, `--fix` adds to .dockerignore |
| Setup (after hook generation) | Run detection, show fix suggestions |
| `--minimal` mode | Output `# warning:` comments to stderr |

## Dev Stack

Stack type `dev` for local development. App services use PID-managed background processes (`.muster/pids/`), infra services use docker compose. Templates in `templates/hooks/dev/` and `dev/infra/`. Scanner detects dev commands from project files (package.json → npm, go.mod → go run, requirements.txt → Django/FastAPI/Flask, etc.) via `_scan_detect_dev_cmds()` in `lib/core/scanner.sh`. Dev app hooks record good deploys (clean git tree) in `.muster/pids/<svc>.deployed`; a deploy whose process dies restarts the last good commit from a `git archive` snapshot (`.muster/pids/<svc>.prev`) and fails, and rollback restores that commit's files (`git restore`, branch unchanged, refuses a dirty tree; docs/deploy/hooks.md). `muster dev` (`lib/commands/dev.sh`) deploys all services then enters a health-watch loop (5s interval), with Ctrl+C triggering cleanup of all services.

## Fleet

Multi-machine deployment via `muster fleet`. Config in `~/.muster/fleets/<fleet>/<group>/<project>/project.json` (`lib/core/fleet_config.sh`); a per-project `remotes.json` is legacy, still read and auto-migrated. Two transports: SSH (direct) and Cloud (WebSocket relay via `muster-tunnel`/`muster-agent`). Two deploy modes: `muster` (remote has muster installed) and `push` (pipe hooks via SSH). Auth tokens stored at `~/.muster/fleet-tokens.json` (600 perms). Auto-pairing for muster mode machines. Sequential or parallel deploy (max 10 concurrent). Dashboard integration shows fleet connectivity. Doctor checks fleet SSH access.

Key files: `lib/core/fleet.sh` (config reader, SSH primitives, token storage), `lib/core/cloud.sh` (cloud transport helpers), `lib/core/groups.sh` (global fleet groups CRUD), `lib/commands/fleet.sh` (CLI handler), `lib/commands/fleet_deploy.sh` (deploy execution), `lib/commands/fleet_sync.sh` (file sync), `lib/commands/fleet_agent.sh` (agent monitoring), `lib/commands/fleet_remote.sh` (`fleet test --json`, `fleet logs`, `fleet restart`, `fleet history`, `_fleet_remote_muster`), `lib/agent/muster-agent.sh` (standalone daemon).

## Muster Assistant

`muster ask` (`lib/commands/ask.sh`) is the client for the paid assistant (protocol: `docs/assistant-and-pairing.md`, guide: `docs/assistant.md`). It requires a Fleet Cloud login (token from `_fleet_cloud_token_get default`), per-project consent stored in `.muster/assistant.json` (gitignored; `--yes` gives consent without a prompt), and it obeys the global kill switch `assistant off`. It streams SSE with `curl -N` through a single `jq` filter, renders markdown in bash, and runs the server-requested tools locally. Read tools run immediately. Action tools need `Run this? [y/N]` (TTY), `--allow-actions` (no TTY) or a stdin `{"approve":id}` (`--json`). The client classifies read vs action itself, and it validates every input: known tool, service exists, no shell metacharacters. Every result and the context go through `lib/core/redact.sh` (`redact_text`, jq-based, fails closed). JSON tool backends run `bin/muster` with a local `muster-assistant` API token (`~/.muster/assistant/local-token`). `_ask_supports` checks for engine-API commands (`logs --tail`, `hooks status`, `rollback --json`, `restart`) and falls back gracefully when they're missing. The deploy failure menu adds "Explain with AI" via `lib/core/assistant.sh` `_assistant_available`. Rollout tools: `muster_rollout_status` (read), `muster_promote` {service, to?|full?}, `muster_abort` (actions); remote over SSH runs them on the server, on Fleet Cloud promote/abort are refused (`_ASK_REMOTE_CLOUD_UNAVAILABLE`, agent allowlist) and rollout status comes from `status --json`. Schemas for the hosted side: docs/assistant-and-pairing.md.

Bring your own AI (`muster ask --provider anthropic|openai|openai-compatible|ollama`, or `ai.provider` in settings; `--provider muster` forces hosted): `lib/commands/ask_byo.sh` runs the agent loop locally and reuses `_ask_run_tool` (same validation, client-decided approvals, redaction, `--server` mapping), emitting the hosted `--json` events (`session.plan: "byo"`, `provider`, `model`; `text`/`tool_request`/`turn_end` generated locally). Wire formats: Anthropic Messages (SSE, thinking blocks echoed unchanged), OpenAI Chat Completions (SSE; openai + openai-compatible), Ollama native `/api/chat` (NDJSON, `num_ctx`). The stream is tee'd: one jq filter renders text live, `_BYO_ASSEMBLE_JQ` rebuilds the turn afterwards. Provider config/keys in `lib/core/ai_provider.sh` (`_ai_resolve` sets `AI_*`, `_AI_ERR`; keys from `MUSTER_AI_API_KEY`/`OPENAI_API_KEY`/`ANTHROPIC_API_KEY`, then keychain via `security -i` on stdin / `secret-tool`, else `~/.muster/tokens/ai.json` 0600; reach curl through a 0600 `-H @file`). Open prompt `lib/core/assistant_prompt.md`, tool schemas `lib/core/assistant_tools.json` (both in the integrity manifest). Consent is per provider (`.providers[p]` in `.muster/assistant.json` / servers.json). Fleet Cloud HTTP calls send `X-Muster-Client: muster-cli/<ver> (<os>; bash <maj.min>)[ $MUSTER_CLIENT_UI]` (`_muster_client_header` in lib/core/cloud.sh); 426 `client_outdated` / 403 `client_unsupported` → "too old for Fleet Cloud — run muster update" (`_cloud_client_rejected`). Tests: `tests/test_ask_byo.sh` (`tests/fixtures/mock_ai.py`).

Remote mode (`muster ask --server <name>`): no project needed; the server must be muster-mode (cloud or SSH). Consent per server in `~/.muster/assistant/servers.json` (0600). Status is fetched first (`server_unreachable` before any session). Tools map to `_fleet_remote_muster` (lib/commands/fleet_remote.sh: status/history/hooks status/deploy/rollback), `muster fleet logs` and `muster fleet restart`; `read_config`/`read_hook`/`muster_doctor`/`propose_hook_edit` return "not available for remote servers yet". Context carries `surface: "cli"` + `remote: {server, transport, …}`.

`muster cloud connect` (`lib/commands/cloud.sh`) installs or updates muster-agent (≥ 0.4.0 for `pair`), runs `muster-agent pair`, offers `install-service` (sudo, or `--user-service`), then polls `muster-agent status --connected`.

## Deploy Activity (Fleet Cloud)

`lib/core/activity.sh` (guide + HTTP contract: docs/cloud-activity.md). `_activity_begin <action>` / `_activity_finish <action> <rc>` wrap `cmd_deploy`, `cmd_rollback`, `cmd_restart`, `cmd_promote`, `cmd_abort` and the fleet `deploy`/`rollback`/`restart` routes. They nest, and only the outermost call reports. `_history_log_event` feeds `_activity_note` (a TSV run file `~/.muster/activity-queue/.run-$$`, safe in subshells; `fleet:<machine>` → one event per server). Deploys use the `_DR_*` summary records. The Ctrl+C exits call `_activity_finish_now … 130`. One event per run goes to `POST $MUSTER_CLOUD_API/api/activity` (default https://cloud.getmuster.dev), with the CLI token on curl's stdin (`-K -`) and `X-Muster-Client` from `_muster_client_header` (lib/core/cloud.sh, shared). Every string goes through `redact_text` (fails closed), IPs become `‹ip›` and paths become `‹path›`. No logs, env values or hook data are sent. Delivery is a background curl (3s connect / 5s max) that never fails the command. Events are queued in `~/.muster/activity-queue/` (0700, max 200) and flushed oldest first. 2xx/4xx/501 remove the event, while offline/5xx/429 keep it. CI waits for the send without flushing. `MUSTER_ACTIVITY_SYNC=1` sends in the foreground (tests). Off switches: `cloud.activity off` (global), `"cloud": {"activity": false}` (muster.json), `MUSTER_CLOUD_ACTIVITY=0`, or not signed in. Source: `MUSTER_DEPLOY_SOURCE=mcp|assistant`/`MUSTER_MCP`/`MUSTER_ASK` → mcp/assistant, `_ci_detected` → ci, `MUSTER_CLIENT_UI` → tui, else cli. `muster cloud activity` (GET /api/activity) and `muster cloud notify test` (POST /api/alerts/test) handle 402 `pro_required` (upsell) and 404/501 (server side not live). Tests: `tests/test_cloud_activity.sh` + `tests/fixtures/mock_activity.py`.

## MCP Server

`bin/muster-mcp` (docs/mcp.md) is a dual-era stdio server: MCP 2026-07-28 (`server/discover`, per-request `_meta` version, `resultType`, `-32022`) plus the `initialize` handshake (2025-11-25 … 2024-11-05). Tools are thin wrappers over `muster … --json`, run with scoped local tokens (`muster-mcp-read` in `~/.muster/mcp/read-token`, `muster-mcp-deploy` only with `--allow-actions`/`MUSTER_MCP_ALLOW_ACTIONS=1`). It never runs hooks directly, never passes `--yes` to deploy/rollback and unsets `MUSTER_APPROVE_HOOKS`. Arguments are validated against each tool's `inputSchema` by a jq validator (`_MCP_VALIDATE_JQ`), then for service/fleet-name existence. Output goes through `redact_text`. Calls run as background workers (`_mcp_spawn`). Protocol output is on fd 3 behind a mkdir lock, `notifications/cancelled` SIGTERMs muster's process group (`muster.pids`), and `progressToken` streams NDJSON events as `notifications/progress`. Adding a tool: define it in `_MCP_TOOLS_JQ` (schema, outputSchema, annotations), write `tool_<name>` (print JSON, return 1 for a tool error), document it in docs/mcp.md and cover it in tests/test_mcp.sh. `muster mcp install|doctor|serve|tools` lives in lib/commands/mcp.sh. 0.8 tools: `rollout_status`, `env_list`/`env_check`/`env_diff`/`env_history`/`flag_list` (read; env tools strip values structurally — redaction alone can't see store secrets), actions `promote`, `abort`, `flag_set` (`local: true` is exempt from `--allow-actions`); resources `muster://rollouts`, `muster://env/{env}`; prompt `rollout_review`.

## CI/CD

`lib/core/ci.sh` (sourced by utils.sh): `_ci_detected` (CI, GITHUB_ACTIONS, GITLAB_CI, …), `_ci_noninteractive` (CI + no TTY, or `MUSTER_NONINTERACTIVE=1`; bin/muster then exports `MUSTER_NONINTERACTIVE=1` and `GIT_TERMINAL_PROMPT=0`), `_ci_annotate`/`_ci_annotate_failure`/`_ci_annotate_health` (GitHub `::error`/`::warning` on stderr; called from `hints_show_for_failure`, deploy/rollback/restart JSON failure paths and health failures; `MUSTER_GITHUB_ANNOTATIONS=off` disables), and `_ci_ssh_hostkey_policy` (`MUSTER_SSH_HOSTKEY_CHECK`: `yes` on CI, `accept-new` otherwise; every `StrictHostKeyChecking=` uses it). Colours: `FORCE_COLOR` forces on, CI defaults off.

No stdin reads without a TTY: `_cred_prompt_password` refuses without one; `cred_env_for_service` takes `MUSTER_CRED_<KEY>` from the environment first; `_hook_stdin_guard` gives hooks `/dev/null`. Any new prompt must check `[[ -t 0 ]]` and say which flag/env var replaces it (`tests/test_ci.sh` feeds an open FIFO as stdin to catch hangs).

`muster ci` (`lib/commands/ci.sh`): `init github|gitlab` (from muster.json; secrets from `_ci_project_facts`), `env [--json]`, `run <command>` — runs the `--json` API with a one-off deploy-scope token (masked, revoked at the end), renders events with one jq filter (`_CIR_RENDER`, `::group::` per service), writes `GITHUB_OUTPUT` (result, deployed, failed, duration, exit-code, summary-json, explain-json), `GITHUB_STEP_SUMMARY` and annotations. The GitHub Action (`action.yml`, inputs as env vars, never interpolated into scripts) installs muster (action checkout, or release tarball verified against `checksums.txt`, tool-cached), muster-tunnel (pinned, checksum-verified) for `cloud-token`, loads `ssh-key` into ssh-agent (requires `known-hosts`), then calls `muster ci run`. `.github/workflows/action-test.yml` runs it on ubuntu + macos against `tests/fixtures/ci-project`. Guide: `docs/ci.md`.

## muster env (config, secrets, flags)

Guide: `docs/env.md`. Store layer `lib/core/env_store.sh`; commands `lib/commands/env.sh` (+ `env_guard.sh`, `env_codegen.sh`), `lib/commands/flag.sh`.

- **Crypto:** all of it is in `muster-crypt` (Go, muster-fleet-cloud `cmd/muster-crypt` + `pkg/envcrypt`, contract in its `docs/ENVCRYPT.md`). Requests go as JSON on stdin and results come back as JSON on stdout; exit 3 = no key, 4 = integrity. Found via `$MUSTER_CRYPT_BIN`, then PATH, then `~/.muster/bin`. Keys live in `~/.muster/env-keys/` (0600) or `$MUSTER_ENV_KEY` (CI).
- **No secrets in argv or temp files:** feed secrets to `_env_crypt`/`jq` through process substitution (`< <(…)`, `--rawfile v <(printf …)`). Never use `--arg`, never here-strings (bash 3.2 writes those to temp files), and never pipe into `_env_crypt`: a pipeline runs it in a subshell and loses `_ENV_CRYPT_OUT`/`_ENV_CRYPT_ERR`. Call `_env_decrypt` directly, not in `$(…)`.
- **Resolution:** `_env_resolve root env required|optional|none` sets `_ENV_RESOLVED` (`{KEY:{value,source,type,secret}}`). Precedence: schema default < base < env config < secrets < flags (`MUSTER_FLAG_*`) < local override (local only) < existing env vars (unless `muster run --override`).
- **Deploy:** `_load_env_file` (utils.sh) loads the store when `muster.json` has `env.source: "muster"`, or when there's no `.env` and `.muster/env` exists. Values are exported in memory only. `_env_name_blocked` refuses PATH/LD_*/NODE_OPTIONS and the like. `_unload_env_file` scrubs secret values from logs written meanwhile (`_redact_scrub_logs`), and deploy `--json` masks each line (`_redact_env_secrets`).
- **Redaction:** `redact_text` also masks `_MUSTER_ENV_SECRET_LITS` (set by `_env_resolve`, never exported), `mstsec1`/`mstrec1` keys and `ENC[muster:v1,…]`.
- **Flags:** `.muster/env/<env>.flags.json` is flagd JSON (`state`, `variants`, `defaultVariant`). `--local` writes `local.override.json`. `muster run` exports `MUSTER_FLAGS_FILE=.muster/runtime/flags.<env>.json`.
- **Tests:** `tests/test_env.sh`. Set `MUSTER_CRYPT_BIN` or have a muster-fleet-cloud checkout next to the repo; without one, only the config/flag tests run.

## Groups

Multi-project orchestration via `muster group`. Config lives in the same `~/.muster/fleets/` tree (`lib/core/groups.sh`); `~/.muster/groups.json` is legacy, still read when present. Groups coordinate deploys across multiple projects. Fleet = one project → many machines. Groups = many projects → one coordinated deploy. Both support SSH and cloud transports.

## App Integrity

File integrity verification via SHA256 manifest (`.muster.manifest`) + optional Ed25519/RSA signature (`.muster.manifest.sig`). Both are local-only artifacts (`.gitignore`d), generated at install/update time. Startup check in `bin/muster` uses inline bootstrap trust chain — verifies manifest signature with raw `openssl`, then hash-checks `app_verify.sh` and `payload_sign.sh` with `shasum` before sourcing. `--no-verify` flag or `MUSTER_NO_VERIFY=true` to bypass. Tamper detection shows which files changed, offers `git checkout` repair + manifest regeneration. `muster verify` command for on-demand checking. Doctor includes integrity check.

Key files: `lib/core/app_verify.sh` (manifest gen/verify), `lib/core/payload_sign.sh` (signing), `lib/commands/verify.sh` (verify command).

## JSON API

Every `--json` command prints only JSON on stdout (NDJSON for streams), human text on stderr, honours the `MUSTER_TOKEN` gate (`_json_auth_gate read|deploy`), and exits non-zero on failure. Escape strings with `_json_str` / `_json_esc` from `lib/core/engine.sh` (never hand-rolled sed). `err`/`warn`/`info` print to stdout — redirect them to stderr in JSON paths. Document shape changes in `docs/ENGINE-API.md` and cover them in `tests/test_engine_api.sh`.

## Bash 3.2 Rules

- No `local -a`, no namerefs, no fractional `read -t`
- Use `printf '%b'` not `echo -e` for ANSI
- Use `printf '%*s'` for padding (not `printf "%-Ns"` with ANSI)
- Use `#`/`-` for progress bars (not `█`/`░`)
- `tput cuu1` + `tput ed` for redraws (no `tput sc/rc`)
- SIGWINCH does not interrupt `read -rsn1` on macOS bash 3.2
- Resolve symlinks in entry points (no `readlink -f` on macOS — use a while loop)

## Editing Guidelines

- All TUI box widths: `W = TERM_COLS - 4`, max 50 (or 56 for banner), min 10
- Colors via variables from `lib/core/colors.sh` (never hardcode escapes)
- Array append: `arr[${#arr[@]}]=value` (not `arr+=()`)
- Test with `bash -n file.sh` for syntax validation
- Tests that touch docker/kubectl/lsof/ssh source `tests/mock_helpers.sh` (fake binaries on PATH); interactive flows use `tests/pty_drive.py` (`"expect=>send"` steps, `--minimal` numbered menus)
