# Changelog

All notable changes to muster are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.9.0] - 2026-12-13

### Added
- `muster demo` runs three file-backed services in a temporary project. Use `--failure` to see an offline build diagnosis.
- `muster contribute`, a local rollback example and `make quick` give new contributors a starting point.
- `muster fleet add NAME --transport cloud` uses the paired agent and its project. Existing `user@host` forms keep their defaults.

### Changed
- The first run offers a demo, a setup preview and the dashboard. Set `MUSTER_SPLASH=1` for the original animation. Redirecting bare `muster` prints a short guide without starting a TUI.
- The Bash dashboard separates project health caches, checks hook changes, and routes fleet pings through the configured transport. Use `muster status` for on-demand remote service checks.
- `muster doctor` releases its output pipe when each category finishes. Duplicate fleet entries report failure.

## [0.8.2] - 2026-11-29

### Added
- `muster setup --deploy-cmd api="./k8s-deploy.sh api"` makes `deploy.sh` run your existing deploy script from the project root (`"deploy_cmd"` → `MUSTER_DEPLOY_CMD`), while health, rollback and logs keep the stack's hooks. Setup finds `deploy.sh`, `*-deploy.sh`, `deploy/*.sh`, and Makefile/justfile `deploy` targets: the wizard offers them and `--scan` suggests them (`deploy_scripts` in `--dry-run --json`). (#19)
- Optional `"k8s": {"kubeconfig": "~/.kube/config"}`, per service or top level. It is exported as `KUBECONFIG` to hooks and used by muster's own kubectl calls (logs, failure diagnosis, status, rollouts, preflight, doctor, setup scan); an inherited `KUBECONFIG` stays the fallback. An unreadable kubeconfig (k3s's root-only `/etc/rancher/k3s/k3s.yaml`) gets a clear hint, and `muster cloud connect` offers to write a systemd drop-in so muster-agent sees `KUBECONFIG` too. (#18)
- Hooks that need sudo: preflight warns before a deploy with no terminal when a hook calls `sudo` and sudo would ask for a password. `muster explain` recognizes `sudo: a terminal is required` / `a password is required` / `no tty present`, and the docs show a narrow `/etc/sudoers.d/<project>-deploy` NOPASSWD rule instead of storing a password. (#28)
- Hooks always run from the project root with `MUSTER_PROJECT_DIR` exported (the remote `project_dir` for SSH services).

### Changed
- `muster deploy` run from the shell returns to the shell instead of showing "Press any key" and then opening the dashboard; `q` quits the bash dashboard. (#25)
- A rolling deploy whose health check fails is logged `"status":"unhealthy"` (with `"health":"unhealthy"`) instead of `ok`; insights counts it as a failure. Additive to the `--json` contract. (#21)
- Hook approval covers every file under `.muster/hooks/`, including shared helpers such as `_common.sh`, `lib/`, nested directories and non-`.sh` files: changing one needs re-approval before any service deploys, rolls back or restarts. `hooks status` marks them `(shared)`; `--json` adds `"shared"` and `_shared/` keys. Existing approvals stay valid; shared files are asked about once. (#29)

### Fixed
- `muster logs <svc> --tail N` (used by Fleet Cloud and `muster ask`) runs a k8s service's own `logs.sh` instead of calling kubectl itself (`--json` reports `source: "hook"`); kubectl is used only when there is no hook or it is the unedited generated one. A failing hook now reports its exit code. (#17)
- `muster hooks status --json` is about 160× faster (28 s → about 175 ms on a 5-service k8s project), so muster-tui no longer stalls before a deploy. The deploy gate's danger scan also ran for single-service deploys only; it now covers every selected service. (#20)
- `muster explain` and the dashboard Next step order a failure against later deploys by position in the event log, so a failure and a fix in the same second are no longer confused. (#21)
- A built-in fix from `muster explain --fix` or the failure menu re-approves the `muster.json` it changed (only when it was approved just before), so the next deploy doesn't stop for approval. (#22)
- "Likely cause" and "Try:" lines wrap at the terminal width (max 80) with a hanging indent, without splitting the suggested command. (#23)
- `muster setup --update` shows each service's health from the merged muster.json instead of "disabled". (#24)
- `muster cloud connect --yes` on servers without systemd or launchd starts muster-agent in the background and waits for it to connect. (#26)
- Dev-stack hooks never stop a PID from a stale PID file that belongs to muster or the session running it (possible after a container restart), and a terminal resize no longer makes a running hook look failed when muster uses its own timeout fallback. (#27)
- SSH remote hooks: exported variables and the `cd` to `project_dir` were joined onto one line, so with two or more variables the values were wrong and the `cd` never ran.

## [0.8.1] - 2026-11-29

### Added
- `muster setup --cmd svc="python3 app.py"` (repeatable) sets a dev/bare service's start command. It is stored once as `"start"` in muster.json and exported to hooks as `MUSTER_START_CMD`, so `deploy.sh` and `rollback.sh` always agree (before, each hook kept its own `START_CMD` copy and setup could leave it empty). On an existing project `--cmd` updates muster.json in place and re-approves it.

### Fixed
- Help and docs match the code: `muster fleet --help` no longer says `init` creates remotes.json (the config lives in `~/.muster/fleets/`) and lists `deploy --sequential/--rolling`; `muster doctor --help` counts its 8 categories (plus Environment); `muster auth --help` puts `logs` in the read scope like the code and docs/ENGINE-API.md. remotes.json / groups.json are documented as legacy.
- Installer: when `~/.local/bin` isn't on PATH it offers (default yes) to add the export to `~/.zshrc` / `~/.bashrc` / `~/.profile` based on `$SHELL` (creating `~/.profile` when nothing else exists, never adding it twice); non-interactive installs do it only with `MUSTER_MODIFY_PATH=1`. muster-tui downloads are verified against the release's `checksums.txt`, with a warning when a release has none; sha256 works with `sha256sum` where `shasum` is missing.
- `muster cloud connect` on a server without systemd or launchd (or when the service install fails) starts `muster-agent run` in the background (PID/log in `~/.muster/`) and explains how to keep it running, and it only says the server "shows up under Servers" after `muster-agent status --connected` succeeds. It says "server" instead of "machine", and `cloud login`/`status` show "Team account" (or the team's name when the relay sends `org_name`) instead of the raw org ID.
- `muster status` counts services whose hooks wait for approval separately ("1 needs approval") instead of as unhealthy, says when the changed file is muster.json, and no longer prints `Try: muster logs  --tail 50` with the service name missing.
- `muster rollback` printed "Rolling back <svc>..." twice; a failed deploy left the "0/1 Deploying <svc>..." progress line and the live log box on screen (they are now replaced by a red "<svc> failed" bar, like the success bar).
- Dev stack: a deploy whose new process dies no longer leaves the app down. If the old version was running, the last successfully deployed commit is restarted from a `git archive` snapshot (your files untouched) and the deploy fails; without a recorded commit the previous command is restarted. Dev rollback now restores the files of the previous successfully deployed commit (branch unchanged, refuses when tracked files have uncommitted changes) instead of just restarting the current code. See docs/deploy/hooks.md.
- Setup enables a health check for dev/bare services when it knows the port (TCP on the detected port) instead of `"enabled": false`; dev/bare `health.sh` now fails when nothing answers on that port (it only checked the PID before) and no port is guessed when the app gives no clue.
- Generated hooks `cd` to the project root first, so `muster status` / `deploy` work from any directory (the dev `health.sh` read its PID file relative to the current directory).
- Bare hooks no longer run `git pull origin main` unconditionally (it failed in repos without a remote): setup enables the per-service `git_pull` when the branch tracks a remote, and muster's pull now runs in the project directory instead of the current one. Without a systemd unit named after the service (or without systemd), bare hooks run the start command under a PID file, or fail with one clear message naming the fix.
- `muster setup --scan` detects plain apps with no framework or containers (`python3 app.py`/`main.py`/`server.py` with requirements.txt or pyproject.toml, `npm start` / `node server.js`, `go run .` for a lone main.go) as a `dev` service with the port read from the source, instead of "Nothing to deploy". Node projects with only a `start` script now get `npm start` (the `dev`-script check always matched before), and Django uses `python3`.

## [0.8.0] - 2026-11-28

### Added
- Blue-green and canary rollouts on plain Kubernetes Deployments, with nothing to install in the cluster: per-service `"strategy"`, `muster rollout status [--watch]`, `muster promote [--to N|--full]`, `muster abort`, gates (pod stability + `health.sh`), version/image/revision on `status --json` and deploy events, `muster setup --strategy svc=canary`. See docs/rollouts.md.
- `muster insights [svc]`: per-phase deploy timing (preflight, git pull, build, pod wait, health, rollout), trends, MTTR and ranked speed-up suggestions with estimated time saved; `--fix` applies safe fixes. Also shown in doctor (Performance), the dashboard Next step and after an unusually slow deploy. See docs/insights.md.
- `muster ask --provider anthropic|openai|openai-compatible|ollama`: bring your own AI. Same tools, approvals and redaction as the hosted assistant, no Fleet Cloud login; keys from the environment or the system keychain (`muster settings --global ai.api_key set`), `ai.provider` makes it the default. Ollama runs fully offline.
- `muster ask --server <name>`: ask about a fleet server from anywhere (tools run on that server).
- Full MCP server (`bin/muster-mcp`, MCP 2026-07-28 plus the initialize handshake): 30 tools with schemas and annotations, resources, prompts, progress and cancellation; read-only by default, actions only with `--allow-actions`. `muster mcp install claude|claude-desktop|cursor|vscode`, `muster mcp doctor`. See docs/mcp.md.
- Deploy activity reporting to Fleet Cloud when signed in (no logs, env values or hook data; IPs and paths masked). Opt out with `muster settings --global cloud.activity off`, `"cloud": {"activity": false}` or `MUSTER_CLOUD_ACTIVITY=0`. `muster cloud activity` and `muster cloud notify test` (Muster Pro alerts). See docs/cloud-activity.md.
- `muster fleet test --json`, `muster fleet logs <server> <svc>`, `muster fleet restart <server> [svcs]`, `muster fleet history <server>`.
- `muster completion bash|zsh|fish` (commands, flags, services, fleet servers, envs) and `muster help <command>`.
- GitHub Action: `uses: Muster-dev/muster@v0` deploys, rolls back, restarts or checks services (locally, over SSH with `ssh-key` + `known-hosts`, or through Fleet Cloud with `cloud-token`). Grouped logs per service, a job summary table with the likely cause of failures, `::error` annotations, and outputs (`result`, `deployed`, `failed`, `summary-json`, `duration`).
- `muster ci init github|gitlab` writes a deploy workflow for the project (dry run on pull requests, deploy on main, environment + concurrency); `muster ci env` lists the secrets it needs; `muster ci run` is the CI engine for any CI system.
- Releases publish `muster-X.Y.Z.tar.gz` and `checksums.txt`.
- Fleet Cloud reads `MUSTER_CLOUD_TOKEN` (and `MUSTER_CLOUD_RELAY` / `MUSTER_CLOUD_ORG`) from the environment.
- `muster env`: config, encrypted secrets and feature flags kept in the repo (`.muster/env`, `muster.env.schema.json`). `init` (imports an existing `.env`), `set` (hidden prompt for secrets), `get`, `unset`, `list`, `diff`, `edit`, `history`, `check` (CI gate), `pull`, `example`, `keygen`, `recipient`, `rekey`. Secrets are encrypted per value to each recipient with hybrid X25519 + ML-KEM-768 by the new `muster-crypt` helper; removing a recipient rotates the data key. See docs/env.md.
- `muster run [--env E] -- <cmd>`: run a command with config, secrets and flags injected; nothing is written to disk.
- `muster flag set|get|list|toggle|unset|reset [--local]`: simple feature flags in flagd's format, delivered as `MUSTER_FLAG_*` env vars and `MUSTER_FLAGS_FILE`.
- `muster env codegen ts|py|go`: zero-dependency typed readers that validate every key at startup and keep secrets out of logs (`[REDACTED]`).
- `muster env guard install`: pre-commit hook that blocks `.env` files, muster keys, unencrypted secrets files and any file containing a secret's value.
- Deploy hooks get the selected env in memory (`env.source: "muster"` in muster.json, or automatically when there is no `.env`). Secret values are masked in deploy logs and in `muster ask`.
- Installer: optional `muster-crypt` (prompt, or `MUSTER_WITH_CRYPT=1`), pinned and checksum-verified.

### Changed
- **MCP (breaking):** the old `muster_*` tools (`muster_list_services`, `muster_deploy`, `muster_write_hook`, `muster_set_credential`, …) are replaced by the new tool set (`project_info`, `status`, `deploy`, `logs`, `history`, `hooks_status`, …). The server no longer writes hooks or credentials; deploys go through hook approvals and default to a dry run. Re-run `muster mcp install <client>`.
- `muster --help` is grouped by task; every error suggests the closest command, flag, service or server and prints a `Try:` line; one symbol set everywhere (✓ ✗ › •); a missing tool prints one install line.
- Startup is about 25× faster (one `shasum -c` for the integrity check).
- Fleet Cloud requests identify the client (`X-Muster-Client: muster-cli/<version> (<os>; bash <x.y>)`); an outdated muster gets "too old for Fleet Cloud — run muster update".
- `MUSTER_DEPLOY_TIMEOUT` is exported to every stack's hooks when `deploy_timeout` is set (was Kubernetes only).
- Fleet commands refuse unknown servers and groups instead of acting on them.
- On CI without a TTY: colours are off unless `FORCE_COLOR` is set, failed hooks and health checks produce GitHub annotations (`MUSTER_GITHUB_ANNOTATIONS=off` to disable), and SSH host keys are checked strictly (`MUSTER_SSH_HOSTKEY_CHECK=yes`; set `accept-new` to opt out).
- Service credentials are read from `MUSTER_CRED_<KEY>` when set, before the keychain or a prompt.
- Global flags (`-q`, `--verbose`, …) after `--` are passed through to the wrapped command instead of being consumed by muster.

### Fixed
- `muster fleet deploy --parallel` (and `--sequential`/`--rolling`) crashed with `_cfg_strategy: unbound variable`.
- `muster fleet group` / `ungroup` did nothing with the `~/.muster/fleets/` layout. A group is now a fleet: `fleet group` moves the servers into it (a server belongs to one group at a time).
- "Approve and deploy", `--yes` and `MUSTER_APPROVE_HOOKS=1` could approve a hook that `muster hooks approve` refuses as dangerous; every approval path now applies the same dangerous-command check (`MUSTER_HOOK_UNSAFE=1` still bypasses it). A line matching several patterns is reported once.
- `muster explain` with no recorded failure no longer calls the newest successful deploy "deploy failed": it says there's nothing to explain (`--json`: `reason: "no_failure"`).
- `muster setup --scan` listed each Kubernetes Deployment twice (manifest name and cluster name); they are merged.
- The canary pause menu listed "Promote to 100%" twice when the next step was 100%.
- Parallel `muster flag set` calls (for example from MCP) could lose writes; the env store is now locked around changes.
- `muster settings --global` could crash; doctor's summary and several no-project hints were wrong.
- Build-context detection no longer loops forever when a service has no source directory.
- The integrity-check failure message respects `NO_COLOR` and non-TTY stderr.
- A deploy without a TTY could hang on a password prompt reading an open stdin (SSH password auth). Prompts now refuse to read without a TTY, hooks get `/dev/null` as stdin, and `fleet add`, `fleet setup-user` and `fleet skill configure` no longer read stdin without a terminal.
- The credential prompt read from the key list instead of the terminal when a service needed more than one credential.

## [0.7.3] - 2026-11-28

### Added
- `muster ask --server <name>`: ask the Muster Assistant about a fleet server from any folder. Status, logs, deploy history and hook approvals are read on that server (SSH or Fleet Cloud) and redacted before they leave this computer; deploy, rollback and restart still need your approval. Consent is asked once per server.
- `muster fleet history <server> [svc] [--all] [--json]`: a server's deploy and rollback history.

## [0.7.2] - 2026-11-28

### Fixed
- `muster restart` (and `fleet restart`, `rollback --json`) waits up to 30 seconds (`MUSTER_HEALTH_WAIT`) for the service to come up before reporting it unhealthy, instead of checking once right after the restart.

## [0.7.1] - 2026-11-28

### Added
- `muster fleet logs <server> <service> [--tail N] [--json]`: read a server's logs over SSH or Fleet Cloud.
- `muster fleet restart <server> [service...] [--yes] [--json]`: restart services on a server (asks first).
- `muster fleet test --json`: per-server connectivity results with latency, for muster-tui and scripts.
- `status --json` and `fleet status --json` report `muster_version`.

### Changed
- Fleet output says "server"/"servers" instead of "machine(s)".
- `muster cloud login` names the login after this computer and its OS, says "Personal account", and lists the next steps; Fleet Cloud wording matches the dashboard (Servers, Access).
- `fleet deploy --dry-run` no longer lists cloud servers as unpaired.

### Fixed
- `muster ask` retries transient network and server errors instead of ending the conversation.
- The `forbidden` scope error in `--json` mode is valid JSON.
- Misaligned borders on fleet list, test, status and results boxes.

## [0.7.0] - 2026-11-26

### Added
- `muster ask`: the Muster Assistant (Fleet Cloud). Reads status, logs, history, doctor and hooks, explains what broke, and proposes actions that only run after you approve them. Everything is redacted on your machine before it's sent (`lib/core/redact.sh`); per-project opt-in in `.muster/assistant.json`; global kill switch `muster settings --global assistant off`; `--json` mode for muster-tui. The deploy failure menu offers "Explain with AI" when you're signed in.
- `muster cloud connect`: pair a server with Fleet Cloud using a code and QR (installs or updates muster-agent, runs `muster-agent pair`, offers to install it as a service). `muster cloud login --qr` prints a QR of the login URL when `qrencode` is installed.
- Offline failure explanations: 42 rules (`lib/core/hints.sh`) turn log lines, exit codes and environment into "Likely cause / Try", with a one-key "Fix: …" entry in the recovery menu when a safe fix exists. `muster explain [service|--last|--log FILE] [--json] [--fix]`. Reference: `docs/troubleshooting.md`.
- Preflight before every deploy: tools, Docker daemon, kube context/namespace, disk, ports, hook permissions, env vars, git state, stale locks, SSH reachability. Fix it / Continue anyway / Abort on a TTY; skip with `--no-preflight`.
- `muster setup --update` re-runs on an existing project, adding new services while keeping your muster.json changes and edited hooks; setup writes atomically (Ctrl+C leaves nothing half-written); health checks are probed before saving.
- "Did you mean…" for mistyped commands, flags and services; a "Next step" line on the dashboard; pickers remember your last choice; `muster doctor` groups output into "Needs attention" and "Fine" and `--fix` covers every fixable rule.
- Engine API for frontends and scripts, documented in `docs/ENGINE-API.md`:
  - `muster setup --scan --dry-run [--json]`: preview what setup would configure (stack, services, health, hook templates, deploy order, warnings) without writing anything
  - `muster hooks status [--json]`: per-file approval state (approved / changed / new / missing), plus muster.json and .env
  - `muster hooks approve --yes [service...] [--json]`: approve pending hooks without a prompt
  - `muster deploy --stop-on-failure` (rest reported as `not_run`) and `--from <service>` to resume
  - `muster rollback <service> --json` with the same events as deploy
  - `muster restart <service> [--json]`: restart.sh hook, `kubectl rollout restart`, `docker compose restart` or `docker restart`, else a clearly announced redeploy
  - `muster logs <service> --tail N [--follow] [--json]`
  - k8s failures in `--json` mode emit a `diagnosis` event (pattern, pod, pod status, hint, events, log tail)
  - richer `status --json` (stack, health target, last deploy, lock holder, k8s replicas, checked_at); `doctor --json` marks checks `fixable`; `history --json` includes `source`
  - `fleet list --json` / `fleet status --json` return one consistent shape for remotes.json and fleet dirs; `cloud status --json`

### Changed
- **Breaking for JSON consumers:** `fleet list --json` returns `machines` and `groups` as arrays of objects, and `fleet status --json` returns `{"status":[…]}` instead of a bare array. muster-tui needs an update to read the new shape.

### Fixed
- JSON output escapes tabs and control characters (log lines with tabs or ANSI colors produced invalid JSON)
- Remote deploys/rollbacks failed with exit 127 when GNU `timeout` was installed (it can't run shell functions)
- The curl/wget-pipe-to-shell dangerous-command patterns never matched
- `setup --scan` no longer turns an image name in docker-compose.yml (e.g. `nginx:alpine` on a `web` service) into an extra service
- `status --json` no longer prints prose into the JSON when a health hook is blocked
- `fleet status` counted healthy services from a field `status --json` never had

## [0.6.2] - 2026-11-26

### Fixed
- One Ctrl+C (or SIGTERM, e.g. cancelling in muster-tui) now cancels a running deploy: the hook and everything it started are stopped, locks released, history records "cancelled", exit code 130. Previously the hook kept running, the lock stayed, and the deploy could be recorded as "ok"
- Per-service `deploy_timeout` is honored for every stack (it only applied to k8s services) in deploy and rollback
- A muster.json that isn't valid JSON gets a clear parse error with line/column
- The live log box's bottom border was one column too wide, leaving stray characters

## [0.6.1] - 2026-11-26

### Fixed
- Installer: pairing muster-tui always failed with a misleading "jq may be missing" warning; it now pairs through the installed CLI (or says it connects on first run), and the version line no longer repeats the name
- `muster doctor` no longer warns about a missing `.env` (it's optional)
- Tests check file modes with GNU `stat` first, so the Linux CI job passes

## [0.6.0] - 2026-11-26

### Added
- `muster cloud login | logout | status`: sign in to Fleet Cloud with a browser device code; the CLI token is stored in the system keychain (0600 file fallback) and fleet/group cloud transport uses it automatically
- Cloud transport speaks to hardened Fleet Cloud agents (v0.3.0+) with plain `muster …` commands: fleet add/test/status/deploy/rollback and group deploy/status work end to end through the relay
- `muster init` alias for `muster setup`
- Setup infers health checks from compose ports, Dockerfile `EXPOSE`, k8s manifests and well-known infra ports
- One-screen quick setup: scan → summary → "Create it" (1 prompt instead of 8 for a typical compose app); per-service questions only under "Customize"
- Deploy summary table (service, result, time, health) and a final `{"event":"summary"}` line in `--json` mode
- Preflight checks before any hook runs: Docker/Compose running, Kubernetes context reachable
- Hook approval prompt (show diff / approve and deploy / abort); `--yes` / `MUSTER_APPROVE_HOOKS=1` for CI
- `muster deploy api web` deploys several services in the order given; flags may come anywhere
- `muster fleet add` creates the fleet config on first use
- muster-tui (the full-screen app) is the recommended default in the installer

### Changed
- Hook approvals live in a per-user trust store (`~/.muster/trust/`) instead of the repo, so teammates no longer see each other's hooks as "tampered"; old in-repo manifests are imported automatically
- Generated hooks are owner-writable (`755`); `muster hooks lock` is opt-in
- Generated `muster.json` no longer contains an absolute `root` path; service names default to their keys
- `muster deploy` / `rollback` exit 1 when any service fails, is blocked, or fails its health check (also in `--json` and CI)
- No ANSI escape codes or spinner frames when output is piped, `NO_COLOR` is set, or `color_mode=never`
- The installer only prompts when a terminal can actually be opened (CI / cloud-init installs work); `MUSTER_YES=1` forces non-interactive
- The token is passed to `muster-tunnel` via `MUSTER_CLOUD_TOKEN`, never on the command line
- Docs: `muster doctor` described as 6 diagnostic categories (not "13 checks"); fixed stale doc paths in CLAUDE.md/llms.txt; hook template counts now include the `dev` stack

### Fixed
- Concurrent `--json` calls could wipe every API token (shared temp file, no lock)
- Editing your own hook made `muster deploy` silently skip the service, print "Deploy complete" and exit 0
- `muster setup --scan` printed a raw `jq: error`
- `--minimal` reported disabled health checks as "unhealthy" (stale shared cache)
- `muster` inside an already configured project started first-run onboarding
- Cloud setup wizard stored the CLI token in plaintext in `~/.muster/settings.json`
- Remote `group add` saved a broken project (jq syntax error); rolling fleet deploy called missing functions; a failed fleet/group deploy retried forever without a TTY
- Tests could write skills and tokens into the real `~/.muster`
- Group deploy service picker matched selections by display name, so picking `api` in one project also selected every other project's `api`; selections are now mapped by item index
- Group deploy service picker deployed *all* services of a project when none of its services were selected; such projects are now skipped (and the progress total reflects the filtered selection)
- Scanner `_scan_hint` ran `grep` with no file arguments when no hint files existed, so it read stdin — hanging `muster setup --scan` (and the test suite) whenever stdin was an open pipe, or detecting services from piped input
- Group remote deploy broke when the deploy identity (e.g. git `user.name`) contained a single quote
- ShellCheck warnings (`--severity=warning`) across `lib/` so `make lint` passes in CI
- `make lint` ran ShellCheck over every file in one process, which was OOM-killed (and CI's ubuntu job cancelled); it now runs one file per invocation

## [0.5.60] - 2026-03-05

### Added
- Per-service deploy locks with team identity (`deploy_name` > git `user.name` > `whoami`); `--force` override; fleet-aware remote locks; dashboard shows `[locked by <name>]`
- Global settings `deploy_name` and `service_lock_timeout`
- First-run onboarding flow (splash → welcome → setup offer) and setup wizard step indicators
- LED dot-matrix splash animation (`lib/tui/matrix.sh`)
- Group deploy service picker: choose "All services" or select individual services per project (`checklist_grouped_select`)
- Group remote deploys auto-detect the remote project directory when none is configured, and forward the host's deploy identity via `MUSTER_DEPLOY_USER`
- New test files: `test_tui.sh`, `test_onboarding.sh`

### Changed
- Group projects are loaded from fleet-dir `project.json` configs
- Hooks are invoked as `bash "$hook"` (deploy, rollback, status, logs, cleanup, dev)
- Remote group/trust commands run with `MUSTER_NO_VERIFY=true`; sync-mode projects skip the remote trust gate
- `muster deploy` refreshes the build-context overlap cache when stale instead of only reading it

### Fixed
- Deploy lock `terminal` field recorded "not a tty" in non-interactive sessions

## [0.5.59] - 2026-03-05

### Added
- 7 new test files: deploy pipeline, rollback, status, doctor, build context, fleet deploy, dev stack (76+ new assertions)
- All 19 test files now pass (272 total assertions)
- CI: ShellCheck installation in GitHub Actions workflow
- CI: macOS compatibility job for bash 3.2 testing

## [0.5.58] - 2026-03-05

### Added
- Comprehensive test suite: fleet skills, fleet config, fleet crypto, skill lifecycle, skill templates, scanner, integrity (7 new test files, 120+ new tests)
- All 12 test files now pass (196 total assertions)

### Fixed
- `config_services()` null byte case pattern bug — `$'\0'` in case expands to empty string matching all keys, silently skipping every service
- Pre-existing `test_config.sh` failures (config_services lists api/redis)

## [0.5.57] - 2026-03-04

### Added
- Built-in skill templates: Discord, Slack, Webhook — all with fleet hook support
- `muster skill create discord/slack/webhook` copies from built-in templates instead of blank stub
- Skill create output now lists available built-in templates

### Changed
- Updated README.md: fleet skills section, fleet encryption/agents, documentation table, expanded commands table
- Updated FLEET.md: fleet skills section, fleet encryption, fleet skill/agent commands
- Updated docs/skills/skills.md: full fleet-aware Discord example, built-in templates section
- Reorganized docs into feature subfolders (deploy, fleet, skills, security, agent)

## [0.5.56] - 2026-03-04

### Added
- Fleet skill hooks: skills now fire during fleet deploy/rollback operations
- New fleet hooks: `fleet-deploy-start`, `fleet-deploy-end`, `fleet-machine-deploy-start`, `fleet-machine-deploy-end`, `fleet-rollback-start`, `fleet-rollback-end`
- Per-fleet skill configuration via `skills.json` (enable/disable skills per fleet, override config)
- Fleet env vars for skills: `MUSTER_FLEET_NAME`, `MUSTER_FLEET_MACHINE`, `MUSTER_FLEET_HOST`, `MUSTER_FLEET_STRATEGY`, `MUSTER_FLEET_MODE`
- `muster fleet skill list/enable/disable/configure` commands
- `run_fleet_skill_hooks()` in `lib/skills/manager.sh` — fleet-aware skill runner with config overlay

## [0.5.55] - 2026-03-04

### Added
- Fleet encryption: RSA-4096 keypair per fleet for encrypted agent reports
- Hybrid encryption: AES-256-CBC session keys wrapped with RSA-4096 (openssl)
- New `lib/core/fleet_crypto.sh` — fleet keygen, encrypt, decrypt, report cache
- Agent report encryption: scouts encrypt reports before pushing to HQ
- Setup Step 5 "Deploy scouts" — agent install integrated into fleet setup wizard
- Push + pull fallback: `fleet agent-status` reads local cache, falls back to SSH

### Changed
- `muster fleet keygen` now generates both signing and fleet encryption keys
- Agent push reports land in `~/.muster/fleets/<fleet>/reports/<host>/`
- Agent status displays encryption indicator and report age

## [0.5.54] - 2026-03-04

### Changed
- Fleet setup wizard: SSH config import, remote auto-detection, existing fleet selection
- Stack picker no longer shows duplicate entries when auto-detecting remote stack

## [0.5.53] - 2026-03-04

### Added
- Fleet directory-based config at `~/.muster/fleets/<fleet>/<group>/<project>/`
- New `lib/core/fleet_config.sh` — foundation API for fleet/group/project CRUD
- Auto-migration from legacy `groups.json` and `remotes.json` to fleet dirs
- Polished fleet setup wizard with streamlined 5-step flow

### Changed
- Fleet commands now read/write from directory structure instead of flat JSON
- Dashboard fleet panel uses fleet dirs with legacy fallback
- Doctor, deploy, sync, and agent commands support fleet dirs
- `groups.sh` delegates to `fleet_config.sh` (function signatures preserved)
- `fleet.sh` config CRUD replaced with shim mapping `_FP_*` to `_FM_*`

## [0.5.51] - 2026-03-04

### Fixed
- Installer now says "Downloading" instead of "Cloning" for fresh installs
- Minor bug fixes

## [0.5.50] - 2026-03-04

### Added
- App file integrity system — SHA256 manifest of all source files, verified on every launch
- `muster verify` command — full file-by-file integrity check (`--quick` for signature only, `--json` for machine output)
- `--no-verify` flag to bypass startup integrity check
- Inline bootstrap trust chain — verifies integrity libs themselves before sourcing (zero-dependency openssl + shasum)
- Tamper detection with interactive repair — shows which files changed, offers `git checkout` + manifest regeneration
- Doctor integration — `muster doctor` now checks app file integrity
- Post-install manifest generation — fresh installs get integrity tracking automatically
- Post-update manifest regeneration — updater regenerates manifest after pulling trusted code
- Makefile targets: `make manifest`, `make manifest-sign`, `make manifest-verify`
- Installer now shows version number during clone/update

## [0.5.47] - 2026-03-04

- Updated updater and minor bug fixes
- Installer now installs from official releases (not source)
- Downgrade protection when switching from source to release channel
- Source mode warnings for non-production use
- Updates panel in settings with changelog viewer
- Fleet Sync (beta)

## [0.5.45] - 2026-03-04

First official release on the Releases channel.

Please report bugs and issues at https://github.com/Muster-dev/muster/issues
