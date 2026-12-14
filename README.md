<p align="center">
  <img src="assets/banner.png" alt="muster" width="100%" />
</p>

<p align="center">
  Run your deploy scripts in order, check each service and roll back when needed.
</p>

<p align="center">
  <a href="https://getmuster.dev">Website</a> · <a href="https://docs.getmuster.dev/getting-started/quickstart">Quickstart</a> · <a href="examples/local-deploy/README.md">Local example</a> · <a href="CONTRIBUTING.md">Contribute</a> · <a href="https://github.com/Muster-dev/muster/issues">Issues</a>
</p>

**muster** is an Apache-2.0 CLI for deployments on your own servers. Keep your
Docker Compose files, Kubernetes manifests or shell scripts. The CLI handles
the order, health checks, logs and recovery. Use it locally, over SSH or
through the optional Fleet Cloud relay for servers behind NAT.

## Try it before connecting a server

Use Bash 3.2 or newer, Git, curl and jq. From a source checkout you can run
these examples without installing muster, signing in or starting a container.

```bash
git clone https://github.com/Muster-dev/muster.git
cd muster
./bin/muster demo
./bin/muster demo --failure
```

The demo runs local hooks for a sample bookshop. It simulates Redis, the API
and the web service using files in a temporary folder. The failure example
shows how `muster explain` diagnoses a failed build offline. The demo removes
its temporary home and project on exit. For a project you can change, follow
the [deploy and rollback walkthrough](examples/local-deploy/README.md).

## Install

```bash
curl -fsSL https://getmuster.dev/install.sh | bash
```

When `~/.local/bin` isn't on your PATH, the installer offers to add it to your
shell profile (`~/.zshrc`, `~/.bashrc` or `~/.profile`, from `$SHELL`).
Without a terminal it only prints the line; set `MUSTER_MODIFY_PATH=1` to add
it anyway (`MUSTER_MODIFY_PATH=0` never touches the profile). The optional
muster-tui download is checked against its release's `checksums.txt`.

Or clone manually:

```bash
git clone https://github.com/Muster-dev/muster.git ~/.muster/repo
mkdir -p ~/.local/bin
ln -s ~/.muster/repo/bin/muster ~/.local/bin/muster
ln -s ~/.muster/repo/bin/muster-mcp ~/.local/bin/muster-mcp
```

Or add to your shell profile (`.zshrc` / `.bashrc`):

```bash
export PATH="$PATH:/path/to/muster/bin"
```

## Quick start

Start in your project. Preview the detected services before creating any files.
If the project uses Kubernetes, the scanner may query your current cluster.

```bash
cd your-project
muster setup --scan --dry-run
```

Run `muster setup` for the guided flow. It writes `muster.json` and shell
scripts in `.muster/hooks/`. Review the scripts and their targets before you
approve changes on a machine. With an existing `api` service, you can also
point muster at your own script.

```bash
muster setup --deploy-cmd api="./deploy.sh api"   # optional
muster hooks api deploy                           # inspect the generated hook
muster deploy --dry-run                           # preview without deploying
```

When the plan looks right, run `muster deploy` and then `muster status`.
Use `muster` to open the dashboard. The [full-screen Go app](https://github.com/Muster-dev/muster-tui)
is optional. Use `muster-tui --demo` with version 1.3 or newer to explore it offline.

Or skip the wizard entirely with flags:

```bash
muster setup --scan                                     # auto-detect everything
muster setup --stack k8s --services api,redis,worker    # explicit
muster setup --scan --health api=http:/health:3000      # scan + custom health
muster setup --scan --namespace production              # set k8s namespace
muster setup --scan --remote api=deploy@prod:/opt/app   # remote SSH deploy
muster setup --help                                     # see all flags
```

## Commands

`muster --help` lists everything by group; `muster help <command>` (or `muster <command> --help`) shows flags and examples. A typo gets a suggestion (`muster stauts` → *Did you mean: status?*), for commands, subcommands, flags, services and fleet servers.

**Deploy**

| Command | Description |
|---------|-------------|
| `muster` | Open the interactive dashboard. Without a terminal, print the starting commands. |
| `muster demo [--failure]` | Exercise local sample hooks and their health checks in a temporary project |
| `muster contribute` | Find a first test, repositories and the contribution guide |
| `muster deploy [svc...]` | Deploy all services in deploy order, or the ones you name (`--dry-run`, `--yes`, `--stop-on-failure`, `--from <svc>`, `--no-preflight`) |
| `muster status` | Health of every service (`--json`) |
| `muster logs <svc>` | Stream logs; `--tail 200` prints and exits (`--follow`, `--json`) |
| `muster rollback [svc]` | Roll a service back (picker without a name) |
| `muster restart <svc>` | Restart without redeploying |
| `muster dev` | Deploy, then watch health every 5s (Ctrl+C cleans up) |
| `muster history [svc]` | Deploy/rollback history (`--all`, `--json`) |
| `muster diff [svc]` | Commits and files changed since the last deploy |

**Rollouts** (Kubernetes, [docs/rollouts.md](docs/rollouts.md))

| Command | Description |
|---------|-------------|
| `muster deploy api --strategy canary` | Blue-green or canary for this run (`--version`, `--no-wait`) |
| `muster rollout status [svc]` | Versions, replicas, traffic share, next gate (`--watch`, `--json`) |
| `muster promote <svc>` | Continue a paused rollout (`--to N`, `--full`) |
| `muster abort <svc>` | 100% of traffic back to the stable version |

**Fleet & Cloud**

| Command | Description |
|---------|-------------|
| `muster fleet` | Fleet manager: one project → many servers (SSH or Fleet Cloud) |
| `muster fleet add <name> --transport cloud` | Use the paired agent of that name and its configured project |
| `muster fleet add <name> user@host` | Add a server (`--mode`, `--transport`, `--port`, `--path`, `--key`) |
| `muster fleet deploy\|status\|rollback [target]` | Act on every server, a group or one server (`--parallel`) |
| `muster fleet logs\|restart\|history <server>` | Logs, restarts and history of one server |
| `muster fleet test [target]` | Connectivity (`--json`) |
| `muster group` | Many projects → one coordinated deploy |
| `muster cloud login\|status\|logout` | Fleet Cloud account (`--qr` for a QR code) |
| `muster cloud connect` | Pair this server: installs muster-agent, shows a code + QR |
| `muster trust` | Accept, reject or revoke deployers for this server |

**Env & Flags** ([docs/env.md](docs/env.md))

| Command | Description |
|---------|-------------|
| `muster env init` | Config + encrypted secrets in the repo (`--from .env`) |
| `muster env set KEY[=VALUE]` | Set a value (no `=VALUE`: hidden prompt) |
| `muster env check` | CI gate: required keys, types, MAC (`--strict`, `--json`) |
| `muster run -- <cmd>` | Run with the env injected, nothing written to disk |
| `muster flag set NAME on` | Feature flags per env (`list`, `toggle`, `--local`) |

**Assistant & AI**

| Command | Description |
|---------|-------------|
| `muster explain [svc]` | Why it failed, in plain words, with a one-key fix (`--fix`, `--log FILE`, `--json`) |
| `muster ask [question]` | Muster Assistant (Fleet Cloud); `--server <name>` asks about a fleet server |

**CI & MCP**

| Command | Description |
|---------|-------------|
| `muster ci init github\|gitlab` | Write a deploy workflow ([docs/ci.md](docs/ci.md)) |
| `muster ci env` | Secrets and env vars a CI deploy needs |
| `muster mcp install <client>` | MCP config for claude, claude-desktop, cursor, vscode (`--write`, `--allow-actions`) |
| `muster mcp doctor` | Start the server and check the handshake |

**Project**

| Command | Description |
|---------|-------------|
| `muster setup` / `muster init` | Guided setup, or flags (`--scan`, `--update`, `--force`, `--help`) |
| `muster hooks [svc] [hook]` | List and inspect hooks; `hooks approve [svc]`, `hooks status` |
| `muster doctor` | Diagnostics (`--fix` repairs what it can) |
| `muster cleanup` | Stuck processes, stale locks, old logs |
| `muster skill add\|list\|create\|configure\|enable\|remove` | Skill addons |
| `muster projects` | Projects registered on this machine |
| `muster completion bash\|zsh\|fish` | Shell completion (see below) |
| `muster uninstall` | Remove muster from the project (`--system`: muster itself) |

**Settings**

| Command | Description |
|---------|-------------|
| `muster settings` | Project settings + global preferences (`--global [key] [value]`) |
| `muster auth create\|list\|revoke` | API tokens for `--json` access |
| `muster addon add\|remove\|list` | Optional components (fleet-cloud, tui) |
| `muster verify` | Check muster's own files for tampering (`--quick`, `--json`) |
| `muster update` | Update muster |

### Shell completion

Completes commands, subcommands, flags, services from `muster.json`, fleet servers and env names. Services, servers and flags are looked up when you press TAB, so the script never needs regenerating.

```bash
echo 'eval "$(muster completion bash)"' >> ~/.bashrc          # bash 3.2+
echo 'eval "$(muster completion zsh)"' >> ~/.zshrc            # zsh, after compinit
muster completion fish > ~/.config/fish/completions/muster.fish
```

## How It Works

muster is an **orchestrator**, not a deployment tool. Your project provides hook scripts that do the actual work — muster runs them in order, shows beautiful output, and verifies health.

### Smart Setup

`muster setup` scans your project first — detects Dockerfiles, docker-compose configs, Kubernetes manifests, language files, and config references. It checks subdirectories too (`docker/`, `k8s/`, `deploy/`, `infra/`). It identifies your stack (k8s, compose, docker, or bare metal) and discovers services automatically. Infrastructure services (redis, postgres, etc.) get pull-only templates instead of build templates.

**On k8s clusters**, the scanner goes further — it queries `kubectl get deployments` to read real deployment names, container ports, and liveness/readiness probes directly from the cluster. Health checks are auto-configured from probe data (HTTP endpoints, TCP ports, or `kubectl rollout status` for deployments without probes). Deploy order is smart: infra services (redis, postgres, meilisearch) are sorted before app services. Services detected from files but not running as k8s deployments are automatically marked `skip_deploy: true`.

You confirm what it found, set deploy order, configure health checks and credentials per service, and muster generates **real working hook scripts** from stack-specific templates — not empty stubs.

If nothing is detected (empty project), it falls back to a conversational question flow. Re-running setup offers **Update (keep my changes)**, which adds new services without clobbering hooks you edited. Setup is atomic: Ctrl+C never leaves partial files.

### When things go wrong

muster explains failures without any AI, using an offline rules engine:

- **Before deploying**, preflight catches the usual suspects: Docker not running, the wrong kube context, a missing namespace, a full disk, a busy port, a non-executable hook, unset env vars, stale locks, an unreachable SSH host. Blocking problems offer *Fix it / Continue anyway / Abort*.
- **When a deploy fails**, you get **Likely cause / Try** above the recovery menu, plus a **Fix: …** entry when there's a safe one-key fix (stop the container holding the port, raise `deploy_timeout`, move the database earlier in `deploy_order`, …).
- **Later**, run `muster explain` (or `--json`), `muster doctor --fix`, or follow the dashboard's *Next step* line.
- **Typos** get a suggestion: `muster deplyo` → *Did you mean: deploy?*

Every rule is listed in [docs/troubleshooting.md](docs/troubleshooting.md).

### Setup creates this in your project:

```
your-project/
├── muster.json              ← config (generated by setup wizard)
└── .muster/
    └── hooks/
        ├── api/
        │   ├── deploy.sh    ← real deploy commands for your stack
        │   ├── health.sh    ← real health check
        │   ├── rollback.sh  ← real rollback logic
        │   ├── logs.sh      ← log streaming
        │   └── cleanup.sh   ← cleanup stale resources
        └── redis/
            ├── deploy.sh
            ├── health.sh
            └── ...
```

### muster.json

Clean, human-readable config:

```json
{
  "project": "myapp",
  "version": "1",
  "services": {
    "api": {
      "name": "API Server",
      "health": {
        "type": "http",
        "endpoint": "/health",
        "port": 8080,
        "timeout": 10,
        "enabled": true
      },
      "credentials": { "mode": "off" },
      "k8s": {
        "deployment": "myapp-api",
        "namespace": "production"
      }
    },
    "redis": {
      "name": "Redis",
      "health": {
        "type": "tcp",
        "port": 6379,
        "timeout": 5,
        "enabled": true
      },
      "k8s": {
        "deployment": "myapp-redis",
        "namespace": "production"
      }
    }
  },
  "deploy_order": ["redis", "api"]
}
```

The `k8s` block is config-driven — change `deployment` or `namespace` in muster.json and all hooks update automatically (hooks read `MUSTER_K8S_*` env vars at runtime). Service keys with underscores are auto-converted to hyphens for k8s names (e.g., `api_v1` → `MUSTER_K8S_SERVICE=api-v1`). `deploy_order` controls sequencing — infra services are auto-sorted first by the scanner.

Operations without hooks are silently skipped — no errors, no empty menu items.

## Dry Run

Preview what a deploy would do — without executing anything:

```bash
muster deploy --dry-run            # all services
muster deploy --dry-run api        # single service
```

Shows the hook script content, credential keys (not values), health check status, remote target, and deploy order. Useful for building confidence before first deploys.

## Remote Deployment (SSH)

Deploy to remote servers via SSH. Hook scripts are piped to the remote host and executed there — output streams back for live display.

```bash
# Setup with remote targets
muster setup --scan --remote api=deploy@prod.example.com:/opt/myapp

# Or configure per-service in muster.json
```

```json
{
  "services": {
    "api": {
      "remote": {
        "enabled": true,
        "host": "prod.example.com",
        "user": "deploy",
        "port": 22,
        "identity_file": "~/.ssh/deploy_key",
        "project_dir": "/opt/myapp"
      }
    }
  }
}
```

Remote services use `ssh user@host "bash -s" < hook.sh` — credentials are exported on the remote side, never sent over the wire as arguments. Health checks and rollbacks also run remotely. Toggle remote on/off in `muster settings`.

## Fleet — Multi-Machine Deployment

Deploy your entire project to multiple machines with a single command. Fleet supports SSH and cloud relay transports with two deploy modes.

```bash
muster fleet init                    # create the default fleet and group
muster fleet add prod-1 deploy@10.0.1.10 --mode muster --path /opt/myapp
muster fleet add prod-2 deploy@10.0.1.11 --mode push
muster fleet group web prod-1 prod-2 # group machines
muster fleet deploy                  # deploy to all machines
muster fleet deploy web              # deploy to a group
muster fleet deploy --parallel       # all machines in parallel
muster fleet status                  # check health across fleet
muster fleet rollback                # rollback across fleet
```

Already paired a server through Fleet Cloud? On your computer, add the
agent by name and check the connection before deploying.

```bash
muster fleet add prod-east --transport cloud
muster fleet test prod-east
```

For an older CLI or an alias, use `muster fleet add east deploy@prod-east --transport cloud --mode muster`.
See [Fleet Cloud setup](docs/fleet/cloud-transport.md) for the server side.

**Two deploy modes:**
- **`muster` mode** — remote has muster installed, runs `muster deploy` remotely
- **`push` mode** — no muster needed, pipes your hook scripts over SSH

**Two transports:**
- **SSH** (default) — direct connection, works on any reachable host
- **Cloud** — WebSocket relay for machines behind NATs/firewalls, end-to-end encrypted (X25519 + NaCl box). Sign in once with `muster cloud login` (device flow; token stored in OS keychain or `~/.muster/tokens/cloud.json`), check status with `muster cloud status`, or sign out with `muster cloud logout`.

**Security:** Fleet uses RSA-4096 keypairs per fleet for encrypted agent reports (AES-256-CBC session keys wrapped with RSA-4096). Ed25519 payload signing with RSA-2048 fallback for tamper detection. Secrets never leave your machine.

**Agents:** Optional scout daemons on remote machines that push encrypted health reports back to HQ. Install with `muster fleet install-agent`.

Fleet machines are configured in `~/.muster/fleets/<fleet>/` directory structure. The dashboard shows a Fleet panel with live connectivity status. See [FLEET.md](FLEET.md) for the full guide.

**Fleet docs:** [Setup Wizard](docs/fleet/setup-wizard.md) | [Deploy Strategies](docs/fleet/deploy-strategies.md) | [Fleet Skills](docs/fleet/skills.md) | [Cloud Transport](docs/fleet/cloud-transport.md) | [Encryption](docs/security/encryption.md) | [Agents](docs/agent/agent.md)

## Groups — Multi-Project Orchestration

Groups coordinate deploys across multiple projects on multiple machines:

```bash
muster group create production                    # create a group
muster group add production api /opt/api          # add projects
muster group add production frontend /opt/web
muster group deploy production                    # deploy all projects in order
```

| | Fleet | Groups |
|---|---|---|
| **What** | One project → many machines | Many projects → one coordinated deploy |
| **Config** | `remotes.json` (per-project) | `~/.muster/groups.json` (global) |
| **Use case** | Scale horizontally | Monorepo, multi-service orchestration |

## CI/CD — GitHub Actions & GitLab

```yaml
- uses: actions/checkout@v4
- uses: Muster-dev/muster@v0
  with:
    command: deploy          # rollback | restart | status | fleet-deploy | …
    services: api web        # empty = all
```

Grouped logs per service, a job summary table (result, duration, health,
commit) with the **Likely cause / Try** for failures, `::error` annotations
on the failing hook, and outputs (`result`, `deployed`, `failed`,
`summary-json`, `duration`). SSH deploys take `ssh-key` + `known-hosts`
(host keys are always checked); Fleet Cloud takes `cloud-token`.

```bash
muster ci init github --yes   # workflow: PR dry run, deploy on main, environment + concurrency
muster ci init gitlab --yes   # .gitlab-ci.yml
muster ci env                 # secrets/env vars your deploy needs
muster ci run deploy          # the action's engine, for any CI
```

On CI without a TTY muster never waits for input, keeps output plain
(`FORCE_COLOR` to override) and reads credentials from `MUSTER_CRED_<KEY>`.
Guide: [docs/ci.md](docs/ci.md).

## Credentials

Off by default. Three modes per service:

1. **Save always** — stored in macOS Keychain (via `security` command). Persists across sessions.
2. **Once per session** — prompted once, kept in memory for the session.
3. **Every time** — prompted on every deploy/rollback.

**Never** in muster.json. **Never** in your project directory. **Never** in git.

Services with stored credentials are flagged with `! KEY` in the dashboard.

## Settings

`muster settings` has two sections:

### Project Settings

Per-service toggles saved to muster.json:

- **Skip deploy** — health-check only, don't deploy
- **Health check** — enable/disable health verification
- **Credentials** — cycle through Off / Save always / Once per session / Every time
- **Remote** — toggle SSH remote deployment on/off per service

### Global Settings

Muster-wide preferences stored in `~/.muster/settings.json`:

| Setting | Default | Description |
|---------|---------|-------------|
| `color_mode` | `auto` | Color output: `auto`, `always`, `never` |
| `log_color_mode` | `auto` | Streamed deploy log colors: `auto`, `raw`, `none` |
| `log_retention_days` | `7` | Days to keep deploy logs |
| `default_stack` | `bare` | Default stack for new projects (`bare`, `docker`, `compose`, `k8s`) |
| `default_health_timeout` | `10` | Health check timeout (seconds) |
| `scanner_exclude` | `[]` | Patterns to exclude from project scanning |
| `update_check` | `on` | Check for muster updates (`on`, `off`) |
| `update_mode` | `release` | Update channel (`release`, `source`) |
| `tui_mode` | `go` | Dashboard TUI backend (`go` when `muster-tui` is installed, or `bash`) |
| `minimal` | `false` | Always use plain-text minimal mode (`true`, `false`) |
| `machine_role` | `""` | Machine role for setup (`local`, `control`, `target`, `both`) |
| `deploy_name` | `""` | Custom deployer identity for locks/history |
| `service_lock_timeout` | `1800` | Stale timeout in seconds for fleet service locks (`60`–`86400`) |
| `signing` | `off` | Sign pushed fleet hook payloads (`on`, `off`) |
| `require_signing` | `off` | Require signed payloads in relay guard (`on`, `off`) |
| `hook_security` | `on` | Per-machine hook approval & dangerous-command gate (`on`, `off`) |
| `deploy_password_hash` | `""` | SHA-256 hash of optional deploy password (set via `deploy_password`) |
| `assistant` | `on` | Muster Assistant (`muster ask`) on this machine (`on`, `off`) |
| `cloud.*` | `{}` | Fleet Cloud connection settings (`cloud.relay`, `cloud.org_id`, `cloud.token_ref`, `cloud.token_id`, `cloud.name`; set via `muster cloud login`) |

Edit interactively via the TUI, or from the command line:

```bash
muster settings --global                        # dump all settings
muster settings --global color_mode never        # set a value
muster settings --global scanner_exclude add old # add exclude pattern
```

## Hook Approvals, Exit Codes & Cancel Behaviour

### Per-Machine Hook Approvals

Hook approvals live per machine in `~/.muster/trust/<sha256-of-project-path>/` (containing `hooks.manifest`, its HMAC signature, and approved copies for diffs) — never inside your project repository. Fresh clones or edited hooks are blocked from running until reviewed and approved on that machine:

```bash
muster hooks approve          # interactive (TTY): shows pending files/diffs and prompts [y/N]
muster hooks approve --yes    # non-interactive (CI/scripts)
muster deploy --yes           # approve pending hooks and deploy (same as MUSTER_APPROVE_HOOKS=1)
```

### Exit Codes & Ctrl+C Cancel

| Exit Code | Meaning |
|-----------|---------|
| `0` | Success (all selected services deployed/rolled back and healthy) |
| `1` | Failure (including a hook that ran past `deploy_timeout`, default 120s), abort, invalid config, lock conflict, or unapproved hooks |
| `130` | Cancelled via Ctrl+C (`SIGINT`) or `SIGTERM` |

Pressing **Ctrl+C** (or sending `SIGTERM`) during a deploy immediately terminates the running hook and its child process tree, releases deploy and service locks, records `cancelled` in `.muster/logs/deploy-events.log` (and emits `{"event":"cancelled"}` in `--json` mode), and exits with code `130`.

## Skills

Addons that extend muster — notifications, monitoring, automation, anything. Skills are bash scripts with a `skill.json` manifest that fire on deploy, rollback, and fleet events.

```bash
muster skill create discord          # scaffold from built-in template
muster skill configure discord       # set API keys
muster skill enable discord          # auto-run on deploy/rollback hooks
```

**Built-in templates:** Discord, Slack, and generic Webhook — all support fleet hooks out of the box. Install community skills from git URLs:

```bash
muster skill add https://github.com/someone/muster-skill-ssl
```

### Fleet Skills

Skills fire during fleet operations too. Per-fleet config lets you send production deploys to `#production-deploys` and staging to `#staging-deploys`:

```bash
muster fleet skill enable production discord
muster fleet skill configure production discord    # override channel ID per fleet
```

Fleet hooks: `fleet-deploy-start`, `fleet-deploy-end`, `fleet-machine-deploy-start`, `fleet-machine-deploy-end`, `fleet-rollback-start`, `fleet-rollback-end`. Skills always execute on your machine — secrets never leave the orchestrator.

See [docs/skills/skills.md](docs/skills/skills.md) for the full skill authoring guide.

## MCP Integration

`muster-mcp` is a full [Model Context Protocol](https://modelcontextprotocol.io) server, so Claude Code, Claude Desktop, Cursor and VS Code can check, explain, deploy and roll back your services. It's pure bash plus `jq` and runs locally over stdio. It speaks MCP 2026-07-28 (`server/discover`) and the older `initialize` handshake (2025-11-25 back to 2024-11-05).

```bash
muster mcp doctor                    # check the server works here
muster mcp install claude            # print `claude mcp add …`
muster mcp install cursor --write    # or claude-desktop / vscode; shows the diff, then writes
```

It's read-only by default. Pass `--allow-actions` to enable `deploy` (dry run by default), `rollback`, `restart`, `hooks_approve` and the fleet actions. Every tool goes through muster's `--json` engine API with a scoped local token, so hook approvals, locks and redaction apply exactly as on the CLI.

There are 21 tools (`project_info`, `status`, `logs`, `history`, `explain`, `doctor`, `hooks_status`, `setup_preview`, `config_get`, `fleet_*` …), resources (`muster://project`, `muster://services/{name}`, `muster://logs/{service}` …) and prompts (`diagnose_failure`, `deploy_checklist`, `rollback_plan`). See [docs/mcp.md](docs/mcp.md).

## Supported Platforms

| Platform | Status | Notes |
|----------|--------|-------|
| **macOS** (Intel & Apple Silicon) | Fully supported | Primary development platform. Uses built-in bash 3.2. Keychain integration via `security` command. |
| **Linux** (x86_64, arm64, armv7) | Fully supported | Any distro with bash 3.2+. Keychain via `secret-tool` or `pass`. |
| **FreeBSD** | Supported | Requires bash 3.2+ installed. |
| **Windows (WSL)** | Fully supported | Runs natively in WSL1/WSL2 — same as Linux. |
| **Windows (Git Bash / MSYS2)** | Partial | Core commands work. TUI features (menu, checklist, spinners) may render incorrectly. No keychain. |
| **Windows (native)** | Not supported | Requires a Unix shell — use WSL instead. |

### Requirements

- **bash 3.2+** — no newer features required (works with macOS default bash)
- **jq** — required for the demo, JSON output and full functionality. Python 3 is a fallback for basic configuration reads.
- **Git and curl** — for installation, updates, repository history and HTTP health checks

Optional tools (detected automatically, features degrade gracefully without them):

| Tool | Used for |
|------|----------|
| `docker` | Docker/Compose stack deploys, dev stack infra services |
| `kubectl` | Kubernetes deploys, health checks, diagnostics |
| `ssh` | Remote deployment over SSH |
| `security` (macOS) | Keychain credential storage |
| `secret-tool` / `pass` (Linux) | Keychain credential storage |

### Tested shells

muster runs in bash but is invoked from any shell — `zsh`, `fish`, `dash`, etc. The entry point (`bin/muster`) has a bash shebang and does not depend on the user's login shell.

## Dev Stack

For local development. App services run as PID-managed background processes, infra services run via docker compose.

```bash
muster setup --stack dev --scan   # detect dev commands from project files
muster dev                        # deploy all + watch health every 5s (Ctrl+C to cleanup)
```

The scanner detects start commands from project files: `package.json` → `npm start`, `go.mod` → `go run .`, `requirements.txt` → Django/FastAPI/Flask detection, etc.

## Deploy Failure Recovery

When a deploy fails, muster doesn't just abort — it shows interactive recovery options:

1. **Retry** — run the same deploy again (fresh log file)
2. **Rollback** — run the service's rollback hook
3. **Rollback & restart** — undo k8s image change + restart pods (k8s update mode only)
4. **Explain with AI** — ask the Muster Assistant what went wrong (when logged in to Fleet Cloud), then back to this menu
5. **Skip and continue** — move on to the next service
6. **Abort** — stop everything

Non-interactive failures end with a `Get help: muster ask` hint. See [Muster Assistant](docs/assistant.md).

On k8s services, muster auto-diagnoses failures before showing the menu — inspecting pod events, logs, and matching 11 known error patterns (ImagePullBackOff, ErrImagePull, ErrImageNeverPull, InvalidImageName, OOMKilled, CrashLoopBackOff, CreateContainerConfigError, RunContainerError, Unschedulable, missing secrets/PVCs, version mismatch). K8s deploy hooks also detect terminal errors early (within ~10s) instead of waiting for the full rollout timeout, and show rolling progress (`"2/3 pods ready"`).

Skills with `post-deploy` hooks (like Discord notifications) fire immediately when a deploy fails — before the recovery menu appears — so your team gets alerted right away. Fleet skills fire on fleet events too — `fleet-deploy-end` notifies your team when a multi-machine deploy completes or fails.

## Doctor

Run diagnostics on your project:

```bash
muster doctor              # check everything
muster doctor --fix        # auto-fix what it can
muster --minimal doctor    # plain text output (PASS/WARN/FAIL lines)
```

Checks across 8 categories (platform & tools, configuration, stack readiness, connectivity, health & runtime, storage & maintenance, deploy readiness, performance; plus environment when `.muster/env` exists): muster.json validity, hook existence and permissions, health check status, tool availability, stale PID files, .env presence, old logs, k8s cluster reachability, fleet connectivity, **build context overlap detection**, and more.

### Build Context Overlap Detection

In monorepos, one service's Docker build context (usually `.`) can contain another service's directory. This causes cache invalidation from unrelated changes, bloated build contexts, and potential secret leakage. muster detects this automatically:

- **Dashboard** — warning banner + "Doctor !" badge on the menu item when issues are found
- **Deploy** — yellow warning line before build starts
- **Setup** — detection runs after hook generation with fix suggestions
- **Doctor** — detailed diagnostics with `--fix` to auto-add directories to `.dockerignore`

Results are cached at `~/.muster/.build_context_cache` and refreshed when `muster.json` or `.dockerignore` changes.

## History

```bash
muster history              # recent deploy/rollback events
muster history --all        # full log
muster history api          # filter by service
```

## Minimal Mode

For scripts and CI pipelines that don't need the TUI:

```bash
muster --minimal              # plain text service status, no interactive dashboard
muster --minimal doctor       # PASS/WARN/FAIL lines, no color or boxes
muster --minimal deploy api   # build context warnings to stderr as comments
```

Minimal mode outputs plain text to stdout and warnings as `# comment`-style lines to stderr, making it easy to pipe and parse.

## App Integrity Verification

muster verifies its own source files haven't been tampered with. On every launch, it checks a SHA256 manifest of all tracked files against what's on disk.

```bash
muster verify              # full file-by-file integrity check
muster verify --quick      # signature-only (fast)
muster verify --json       # machine-readable output
muster --no-verify ...     # bypass startup check
```

The manifest is generated automatically during install and updates. If tampering is detected, muster shows which files changed and offers to repair via `git checkout`.

The startup check uses an inline bootstrap trust chain — it verifies the integrity libraries themselves (via raw `openssl` + `shasum`) before sourcing them, so no muster code runs unchecked.

## Documentation

| Topic | Guide |
|-------|-------|
| **Deploy** | [Deploy Flow](docs/deploy/deploy.md) · [Hooks](docs/deploy/hooks.md) · [Setup Wizard](docs/deploy/setup-wizard.md) |
| **Fleet** | [Fleet Guide](docs/fleet/fleet.md) · [Setup Wizard](docs/fleet/setup-wizard.md) · [Deploy Strategies](docs/fleet/deploy-strategies.md) · [Cloud Transport](docs/fleet/cloud-transport.md) |
| **Skills** | [Authoring Guide](docs/skills/skills.md) · [Marketplace](docs/skills/marketplace.md) · [Fleet Skills](docs/fleet/skills.md) |
| **Security** | [Encryption](docs/security/encryption.md) · [Signing](docs/security/signing.md) · [Integrity](docs/security/integrity.md) |
| **Agents** | [Agent Guide](docs/agent/agent.md) · [Installation](docs/agent/installation.md) |
| **Assistant** | [muster ask & cloud connect](docs/assistant.md) · [Protocol](docs/assistant-and-pairing.md) |
| **CI/CD** | [GitHub Actions, GitLab, generic CI](docs/ci.md) · [Engine API (`--json`)](docs/ENGINE-API.md) |

See [docs/docs-index.md](docs/docs-index.md) for the full index.

## Philosophy

- **Bash 3.2+** — use the shell shipped with macOS or Linux
- **Modular** — each file does one thing
- **Your scripts, your way** — muster orchestrates, you decide how things deploy
- **Stack agnostic** — Docker, k8s, bare metal, cloud — if you can script it, muster can run it
- **Beautiful by default** — spinners, progress bars, live log boxes, color-coded everything
- **Graceful degradation** — missing tools disable features, never crash

## Contributing

[Start with a small patch](CONTRIBUTING.md). Add a scanner fixture for a stack
you use, improve an error message or share an integration. A reproducible
[issue](https://github.com/Muster-dev/muster/issues/new/choose) is useful too.

```bash
make quick    # scanner, first run and local rollback
make lint     # syntax and ShellCheck
make test     # full suite
```

## License

Apache License 2.0 — see [LICENSE](LICENSE) for details.

Copyright 2026 Ricky Eipper. You must retain copyright and attribution notices in any copy or derivative work.
