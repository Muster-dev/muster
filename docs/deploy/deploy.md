# Deploy

Deploy services defined in `muster.json`. Executes hooks, runs health checks, and provides interactive failure recovery.

## Quick Start

```bash
muster deploy              # interactive: pick all or select services
muster deploy api          # deploy one service
muster deploy --dry-run    # preview deploy plan without executing
muster deploy --json       # stream deploy events as NDJSON
muster deploy --force      # override an existing deploy lock
muster deploy --stop-on-failure   # stop at the first failure (no recovery menu)
muster deploy --from web   # resume: start at web in deploy order
muster restart api         # restart a running service without redeploying
```

## Deploy Flow

1. **Load config** -- reads `muster.json` and auto-loads `.env` from the project root
2. **Acquire deploy lock** -- prevents concurrent deploys (skip with `--force`)
3. **Deploy password gate** -- if configured, prompts for deploy password
4. **Resolve services** -- reads `deploy_order` from config, filters out `skip_deploy: true` services
5. **Interactive selection** -- if >1 service in a TTY, prompts "All services" or "Select services"
6. **Pre-authenticate SSH** -- collects SSH passwords for remote services up front
7. **For each service:**
   - Run `pre-deploy` skill hooks
   - Auto `git pull` (if configured)
   - Security check on the hook script
   - Execute `deploy.sh` hook (or justfile `deploy` recipe)
   - Verify deploy output (warnings for empty logs, <1s deploys, missing success markers)
   - Run `post-deploy` skill hooks
   - Execute `health.sh` hook
8. **Release deploy lock**

## Interactive Service Selection

When deploying all services in a TTY with more than one service configured, muster shows a menu:

| Option | Behavior |
|--------|----------|
| All services | Deploy every service in `deploy_order` |
| Select services | Opens a checklist to pick specific services |
| Back | Cancel and return to dashboard |

In non-interactive mode (CI, scripts, `--json`), all services deploy without prompting.

## Deploy Order

Services deploy in the order specified by `deploy_order` in `muster.json`. If `deploy_phases` is configured, services are reordered to match phase ordering. Infrastructure services (redis, postgres, etc.) are auto-sorted before app services during setup.

## Dry-Run Mode

```bash
muster deploy --dry-run
muster deploy --dry-run api
```

Previews the deploy plan without executing anything. For each service, shows:

- Hook file path and first 10 lines of the script
- Credential key names (without fetching values)
- Health check status (enabled/disabled)
- Remote deploy target (if configured)
- Git pull config (if configured)

## Preflight

Before any hook runs, `muster deploy` checks what the selected services need (`lib/core/preflight.sh`):

- the tools the hooks use (docker, compose v1/v2, kubectl) and whether the Docker daemon is reachable
- the kube context exists, the cluster answers, and the configured namespaces exist; you also get a warning when the context looks like production and the project doesn't. Each `k8s.kubeconfig` the services use is checked separately, and an unreadable kubeconfig (k3s's root-only `/etc/rancher/k3s/k3s.yaml`) is reported as such, with the fix ([hooks.md](hooks.md#kubeconfig-k8skubeconfig))
- free disk space
- ports for dev/bare services aren't held by another process (muster's own previous instance is fine)
- deploy hooks exist and are executable
- env vars that hooks or compose files reference without a default are set (`${VAR:?}` blocks; plain `$VAR` warns)
- git: a dirty tree when `git_pull` is on, or being behind upstream (no fetch) when it's off
- stale service locks, and SSH reachability for remote services

A check that passes prints nothing. A problem prints one line that says what to do. When a problem would make the deploy fail (it's *blocking*), a TTY offers **Fix it / Continue anyway / Abort**. Fix it runs the suggested command, then re-checks. Without a TTY, muster prints the problems and exits 1. `--minimal` prints `# error:` / `# warning:` lines on stderr. A clean result is cached for `MUSTER_PREFLIGHT_TTL` seconds (default 60). Skip everything with `muster deploy --no-preflight`.

## Deploy Failure Recovery

When a deploy hook exits non-zero, muster shows the last 5 log lines, runs K8s diagnostics (if applicable), and explains the failure with the offline rules engine. The **Likely cause / Try** lines come from [troubleshooting](../troubleshooting.md). muster then fires `post-deploy` skill hooks with `MUSTER_DEPLOY_STATUS=failed` and presents an interactive menu:

| Option | Behavior |
|--------|----------|
| Retry | Re-run the same service's deploy hook with a fresh log file |
| Fix: \<action\> | (when the matched rule has a fix) Run the fix, e.g. stop the container holding the port or raise `deploy_timeout`, then retry |
| Rollback & restart | (K8s update deploys only) `kubectl rollout undo` + `kubectl rollout restart` |
| Rollback \<name\> | Execute the service's `rollback.sh` hook |
| Skip and continue | Mark as skipped, continue to the next service |
| Abort | Stop the entire deploy |

The entire deploy execution for each service is wrapped in a `while true` retry loop, so "Retry" seamlessly loops back.

In non-interactive mode, deploy aborts immediately on failure (exit code 1); the Likely cause / Try lines are still printed. In `--json` mode a `{"event":"hint","service":…,"hint":{…}}` line follows the failed `done` event. Esc in the menu means Abort.

Every failure (deploy, rollback, health check) is recorded in `.muster/logs/.last_failure`. You can come back to it later:

```bash
muster explain            # the last failure, in plain words
muster explain api        # api's newest log
muster explain --fix      # explain, then offer the fix
muster explain --json     # for muster-tui and scripts
```

A built-in fix that edits `muster.json` (raise `deploy_timeout`, reorder `deploy_order`, fix `health.port`) re-approves `muster.json` on this machine afterwards, but only when it was approved right before the fix. muster prints one line when it does. A hand edit that wasn't approved still has to be approved.

Failed health checks get the same treatment. muster probes the check and reports a wrong port (pointing at the port the service is actually listening on), nothing listening, a timeout, HTTP 5xx or HTTP 4xx.

### Stop on failure and resume

`--stop-on-failure` skips the recovery menu: the deploy ends after the first failed service and the rest are reported as `not_run` (in the table and in the JSON `summary`). Fix the problem, then resume with `--from <service>`, which starts at that service in deploy order (after `deploy_phases` reordering):

```bash
muster deploy --json --stop-on-failure
muster deploy --json --from web
```

## Restart

`muster restart <service> [--json] [--yes]` restarts a running service without rebuilding it. First match wins:

| Method | When |
|--------|------|
| `restart.sh` hook (or a `restart` justfile recipe) | the service has one (approval + security checks apply) |
| `kubectl rollout restart deployment/<name>` + `rollout status` | k8s services |
| `docker compose -f <file> restart <service>` | compose services |
| `docker restart <container>` | docker services |
| redeploy (`muster deploy <service>`), announced first | anything else (bare, dev) |

Remote services run the command on their remote host. With `--json` it emits the same events as rollback (`start` with `method` and `stack`, `log`, `done`, `health`, `summary`). See [ENGINE-API.md](../ENGINE-API.md).

## Rollback

`muster rollback <service>` runs the service's `rollback.sh`. `--json` streams `start` / `log` / `done` / `diagnosis` / `health` / `summary` events, exits 0 when rolled back and 1 otherwise, and never shows the recovery menu.

## Timeout

Deploy hooks are subject to a configurable timeout. The default is 120 seconds, overridable per-service via `deploy_timeout` in `muster.json`:

```json
{
  "services": {
    "api": {
      "deploy_timeout": 300
    }
  }
}
```

The timeout value is exported as `MUSTER_DEPLOY_TIMEOUT` for hooks to read. If a hook exceeds the timeout it is stopped (the hook's exit code is 124, shown as a timeout), and the deploy counts as failed (muster exits 1).

## Start command

Services on the `dev` and `bare` stacks run a start command (`python3 app.py`,
`npm start`, `go run .`). Setup detects it and stores it once per service as
`"start"` in `muster.json`; set or change it with
`muster setup --cmd web="python3 app.py"` (repeatable; on an existing project
it updates muster.json in place and re-approves it):

```json
{
  "services": {
    "web": {
      "start": "python3 app.py"
    }
  }
}
```

It is exported to every hook as `MUSTER_START_CMD`, so `deploy.sh` and
`rollback.sh` always run the same command. The `START_CMD` written into
generated hooks is only a fallback for older configs and for running a hook by
hand.

## Deploy command

To deploy a service with a script the project already has, use
`muster setup --deploy-cmd api="./k8s-deploy.sh api"` (repeatable; on an
existing project it updates that service in place). It is stored as
`"deploy_cmd"` in `muster.json`, exported to every hook as `MUSTER_DEPLOY_CMD`
(empty when unset), and the generated `deploy.sh` runs it from the project
root; health, rollback and logs keep the stack's hooks. See
[hooks.md](hooks.md#wrapping-an-existing-deploy-script).

## Health Checks

After a successful deploy, muster runs the service's `health.sh` hook (if health is enabled and the hook exists). If the health check fails, an interactive menu offers:

| Option | Behavior |
|--------|----------|
| Continue anyway | Proceed to the next service |
| Rollback \<name\> | Run the rollback hook |
| Abort | Stop the deploy |

## Skill Hooks

Skills can hook into the deploy lifecycle. Hooks fire per-service:

| Hook | When | MUSTER_DEPLOY_STATUS |
|------|------|----------------------|
| `pre-deploy` | Before the deploy hook runs | (not set) |
| `post-deploy` | After deploy completes or fails | `success`, `failed`, or `skipped` |

Skill hook failures are non-fatal -- muster warns and continues. On deploy failure, `post-deploy` fires immediately (before the user responds to the recovery menu), so notifications go out in real time.

## MUSTER_DEPLOY_STATUS

Set after each service's deploy attempt and exported for skill hooks:

| Value | Meaning |
|-------|---------|
| `success` | Deploy hook exited 0 |
| `failed` | Deploy hook exited non-zero or timed out |
| `skipped` | User chose "Skip and continue" in the failure menu |

## Remote Deployment

Services with `remote` configured in `muster.json` deploy via SSH:

```json
{
  "services": {
    "api": {
      "remote": {
        "enabled": true,
        "host": "prod.example.com",
        "user": "deploy",
        "port": 22,
        "project_dir": "/opt/app"
      }
    }
  }
}
```

Remote deploys pipe the hook script to the target via `ssh user@host "bash -s"`. Credential and K8s environment variables are exported on the remote side. SSH passwords for password-authenticated hosts are collected up front (before the deploy loop) to avoid repeated prompting.

## Git Pull Before Deploy

Per-service `git_pull` config runs `git pull` automatically before the deploy hook:

```json
{
  "services": {
    "api": {
      "git_pull": {
        "enabled": true,
        "remote": "origin",
        "branch": "main"
      }
    }
  }
}
```

For remote deploys, git pull runs via SSH on the target machine. If git pull fails, an interactive menu offers Retry, Skip, or Abort. In non-interactive mode, git pull failures are skipped with a warning.

## K8s Smart Rollout Wait

K8s deploy templates use `_k8s_smart_wait()` instead of bare `kubectl rollout status --timeout`. This function:

1. Starts the rollout in the background
2. Polls pod status every 5 seconds
3. Prints progress (`"2/3 pods ready (15s)"`)
4. Detects terminal errors immediately: `ErrImageNeverPull`, `ImagePullBackOff`, `CrashLoopBackOff`, `OOMKilled`, `CreateContainerConfigError`, `RunContainerError`, `InvalidImageName`
5. On terminal error: prints the error, shows pod events/logs, kills the rollout wait, exits non-zero

## JSON Mode

```bash
muster deploy --json
```

Streams NDJSON (one JSON object per line) for programmatic consumption. Events:

| Event | Fields |
|-------|--------|
| `start` | `service`, `name`, `index`, `total`, `log_file` |
| `git_pull` | `service`, `remote`, `branch`, `status` |
| `log` | `service`, `line` |
| `done` | `service`, `status` (`success`/`failed`/`timeout`), `exit_code` |
| `health` | `service`, `status` (`checking`/`healthy`/`unhealthy`) |
| `verify_warning` | `service`, `message` |
| `dry_run` | `service`, `name`, `index`, `total`, `hook`, `hook_lines` |
| `diagnosis` | `service`, `pattern`, `summary`, `hint`, `pod`, `pod_status`, `details`, `log_tail` (k8s failures) |
| `error` | `reason` (`hooks_not_approved`/`preflight_failed`/`unknown_service`), `message`, `files`, `services` |
| `stopped` | `reason`, `after`, `remaining` (`--stop-on-failure`) |
| `complete` | `total`, `dry_run` |
| `summary` | counts (`deployed`, `failed`, `skipped`, `not_run`, `rolled_back`), `exit_code`, `services[]` |

The full contract for every `--json` command is in [ENGINE-API.md](../ENGINE-API.md).

## Deploy Lock

Muster acquires a lock before deploying to prevent concurrent deploys. The lock is released when the deploy completes or the process exits. Use `--force` to override an existing lock.

Fleet deploys and group deploys also block local deploys via separate lock files (`.muster/.fleet_deploying` and `~/.muster/.group_deploying`).

## Deploy Verification

After each successful deploy, muster runs three non-blocking checks:

1. **Empty log** -- warns if the deploy produced no output
2. **Suspiciously fast** -- warns if the deploy completed in less than 1 second
3. **Success markers** -- warns if the log output contains no recognized success keywords (deployed, started, built, running, etc.)

These are warnings only and never block the deploy.
