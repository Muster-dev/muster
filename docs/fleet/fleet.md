# Fleet — Multi-Machine Deployment

> For a quick overview, see [FLEET.md](../../FLEET.md) in the project root.

Deploy your project to multiple machines. Fleet supports two transports and two deploy modes:

**Transports:**
- **SSH** (default) — Direct SSH connection. Works on any LAN or reachable host.
- **Cloud** — Route through a cloud relay via WebSocket tunnel. Works across LANs, NATs, and firewalls. Requires `muster-agent` on remote + `muster-tunnel` on your machine.

**Deploy modes:**
- **`muster` mode** — Remote has muster installed. Runs `muster deploy` on the remote.
- **`push` mode** — No muster needed on remote. Pipes your hook scripts over SSH (or cloud tunnel).

## Quick Start

For a server paired with Fleet Cloud, see [Connect your first server](cloud-transport.md#connect-your-first-server).
The commands below illustrate the SSH setup.

```bash
# 1. Initialize fleet config
muster fleet init

# 2. Add machines
muster fleet add prod-1 deploy@10.0.1.10 --mode muster --path /opt/myapp
muster fleet add prod-2 deploy@10.0.1.11 --mode push

# 3. Group machines
muster fleet group web prod-1 prod-2

# 4. Deploy
muster fleet deploy              # all machines (follows deploy_order)
muster fleet deploy web           # deploy to a group
muster fleet deploy prod-1        # deploy to one machine
muster fleet deploy --parallel    # all machines in parallel
muster fleet deploy --dry-run     # preview without executing
```

## Setup (CLI)

All fleet setup is done via CLI flags. Once configured, use the dashboard or `muster fleet` for operations.

### Initialize

```bash
muster fleet init
```

Creates the fleet config under `~/.muster/fleets/` (a `default` fleet with a
`default` group):

```
~/.muster/fleets/<fleet>/fleet.json
~/.muster/fleets/<fleet>/<group>/group.json            ← deploy_order
~/.muster/fleets/<fleet>/<group>/<project>/project.json ← one server
```

> A per-project `remotes.json` (the format the rest of this page shows in
> places) is legacy: muster still reads it and migrates it to
> `~/.muster/fleets/` on first use.

### Add a Machine

```bash
muster fleet add <name> user@host [options]
```

| Flag | Description |
|------|-------------|
| `--mode, -m <muster\|push>` | Deploy mode (default: `push`) |
| `--port, -p <N>` | SSH port (default: `22`) |
| `--path <dir>` | Project directory on remote |
| `--key, -k <file>` | SSH identity file |

**Examples:**

```bash
# Muster mode — remote has muster installed
muster fleet add prod-1 deploy@10.0.1.10 --mode muster --path /opt/myapp

# Push mode — pipe hooks via SSH (no muster needed on remote)
muster fleet add prod-2 deploy@10.0.1.11 --mode push

# Custom SSH port and identity file
muster fleet add staging deploy@staging.example.com -p 2222 -k ~/.ssh/staging-key
```

After adding, muster tests SSH connectivity. For `muster` mode machines, it also attempts **auto-pairing** (see [Auth Pairing](#auth-pairing) below).

### Remove a Machine

```bash
muster fleet remove <name>
```

Removes the machine from `remotes.json`, all groups, deploy order, and deletes the stored token.

### Create Groups

```bash
muster fleet group <name> <machine1> [machine2 ...]
```

Groups let you target a set of machines. All listed machines must exist in `remotes.json`.

```bash
muster fleet group web prod-1 prod-2
muster fleet group staging staging-1
```

### Remove a Group

```bash
muster fleet ungroup <name>
```

### Deploy Order

Set `deploy_order` in the group's `group.json` (legacy: in `remotes.json`). Groups are deployed in this order; machines within a group follow array order.

```json
{
  "deploy_order": ["staging", "web"]
}
```

With this config, `muster fleet deploy` deploys to all `staging` group machines first, then all `web` group machines. Machines not in any ordered group deploy last.

## Operations (TUI + CLI)

These commands work both from the CLI and from the interactive fleet manager (dashboard > Fleet, or bare `muster fleet`).

### List

```bash
muster fleet list           # TUI box view
muster fleet list --json    # raw JSON
```

### Test Connectivity

```bash
muster fleet test               # test all machines
muster fleet test prod-1        # test one machine
muster fleet test web           # test a group
```

Tests SSH connectivity and token validation (for `muster` mode machines).

### Deploy

```bash
muster fleet deploy [target] [--parallel] [--dry-run] [--json]
```

| Flag | Description |
|------|-------------|
| `--parallel` | Deploy to all target machines concurrently (max 10 SSH connections) |
| `--dry-run` | Preview deploy plan without executing |
| `--json` | Output as NDJSON events |

**Sequential deploy (default):** Deploys to each machine one at a time. On failure, shows last log lines and a recovery menu: Retry / Skip and continue / Abort.

**Parallel deploy:** Spawns background processes per machine (capped at 10 concurrent SSH connections). Shows a live progress spinner, then a results summary. On failures, offers: Retry failed / View logs / Continue.

### Status

```bash
muster fleet status [target] [--json]
```

For `muster` mode machines with tokens, queries remote `muster status --json` to show per-service health counts (e.g., `3/3 healthy`).

### Rollback

```bash
muster fleet rollback [target] [--parallel]
```

Same mechanics as deploy — rolls back each machine sequentially or in parallel.

## Config: `remotes.json`

Lives in your project root alongside `deploy.json`. Example:

```json
{
  "machines": {
    "prod-1": {
      "host": "10.0.1.10",
      "user": "deploy",
      "port": 22,
      "identity_file": "~/.ssh/prod-key",
      "project_dir": "/opt/myapp",
      "mode": "muster"
    },
    "prod-2": {
      "host": "10.0.1.11",
      "user": "deploy",
      "port": 2222,
      "mode": "push"
    }
  },
  "groups": {
    "web": ["prod-1", "prod-2"],
    "staging": ["staging-1"]
  },
  "deploy_order": ["staging", "web"]
}
```

### Machine Fields

| Field | Required | Default | Description |
|-------|----------|---------|-------------|
| `host` | yes | — | IP address or hostname |
| `user` | yes | — | SSH user |
| `port` | no | `22` | SSH port |
| `identity_file` | no | — | Path to SSH private key |
| `project_dir` | no | — | Project path on remote (for `cd` before deploy) |
| `mode` | no | `push` | `muster` or `push` |
| `transport` | no | `ssh` | Transport layer: `ssh` or `cloud` |

## Auth Pairing

Machines in `muster` mode need an auth token to run `muster deploy` on the remote. Tokens are stored locally in `~/.muster/fleet-tokens.json` (600 permissions, never in git).

### Auto-Pair

When you `muster fleet add` a machine with `--mode muster`, auto-pairing is attempted:

1. SSH connectivity test
2. Check if remote has `muster` installed
3. Check if remote already has tokens (can only bootstrap if 0 tokens exist)
4. SSH in and create token: `muster auth create fleet-<hostname> --scope deploy`
5. Store token locally
6. Verify token works

If auto-pair fails (no muster on remote, remote already has tokens, etc.), it prints manual instructions.

### Manual Pair

```bash
# On the remote machine:
muster auth create fleet-main --scope deploy
# Copy the raw token output

# On your local machine:
muster fleet pair prod-1 --token <raw-token>
```

### Token Storage

Tokens are stored at `~/.muster/fleet-tokens.json`:

```json
{
  "tokens": {
    "deploy@10.0.1.10:22": "abc123...",
    "deploy@staging.example.com:2222": "def456..."
  }
}
```

Keyed by `user@host:port` so the same remote reuses its token across projects.

### How Tokens Are Used

During fleet deploy, muster passes the token as an environment variable in the SSH command:

```
ssh deploy@10.0.1.10 "MUSTER_TOKEN=<token> muster deploy"
```

The remote muster instance validates the token via its auth system. Push mode doesn't need tokens — hooks run directly via SSH.

## SSH Setup

Fleet uses SSH with `BatchMode=yes` (no interactive prompts). Your SSH must be configured for passwordless access.

### SSH Key Setup

```bash
# Generate a deploy key (if you don't have one)
ssh-keygen -t ed25519 -f ~/.ssh/deploy-key -N "" -C "muster-fleet"

# Copy to remote
ssh-copy-id -i ~/.ssh/deploy-key deploy@10.0.1.10

# Test
ssh -i ~/.ssh/deploy-key deploy@10.0.1.10 "echo ok"

# Add to fleet
muster fleet add prod-1 deploy@10.0.1.10 --key ~/.ssh/deploy-key --mode push
```

### SSH Config (Recommended)

For cleaner setups, configure `~/.ssh/config`:

```
Host prod-1
    HostName 10.0.1.10
    User deploy
    Port 22
    IdentityFile ~/.ssh/deploy-key
    StrictHostKeyChecking accept-new

Host staging-*
    User deploy
    IdentityFile ~/.ssh/staging-key
    Port 2222
```

Then add machines using the SSH config alias:

```bash
muster fleet add prod-1 deploy@10.0.1.10 --key ~/.ssh/deploy-key
```

### SSH Options

Fleet uses these SSH options by default:

| Option | Value | Purpose |
|--------|-------|---------|
| `ConnectTimeout` | `10` | Fail fast on unreachable hosts |
| `StrictHostKeyChecking` | `accept-new` | Auto-accept new host keys, reject changed ones |
| `BatchMode` | `yes` | No interactive password prompts |

### Firewall / Network

- Ensure SSH port (default 22) is open between your machine and fleet targets
- For `muster` mode, the remote must have `muster` installed and a project set up at `project_dir`
- For `push` mode, the remote only needs `bash` — hooks are piped via stdin

### Troubleshooting SSH

```bash
# Test connectivity
muster fleet test prod-1

# Verbose SSH debug (manual)
ssh -v -o BatchMode=yes deploy@10.0.1.10 "echo ok"

# Common issues:
# - "Permission denied" → SSH key not authorized on remote
# - "Connection timed out" → Firewall blocking SSH port
# - "Host key verification failed" → Remote host key changed
# - "No route to host" → Network/DNS issue
```

## Dashboard Integration

When `remotes.json` exists, the dashboard shows a **Fleet** panel with live connectivity status (green/red dots per machine). The "Fleet" action in the dashboard opens the fleet manager where you can deploy, check status, test connections, and rollback.

Fleet setup (init, add, remove, group, ungroup, pair) is CLI-only.

## Doctor Integration

`muster doctor` includes a fleet connectivity check when `remotes.json` exists. It tests SSH access to each machine and reports pass/warn/fail.

## Cloud Transport

Cloud transport routes commands through a WebSocket relay, so machines don't need direct SSH access. Useful when fleet machines are behind NATs, firewalls, or on different LANs.

### Requirements

- **Your machine:** `muster-tunnel` CLI helper (installed to `~/.muster/bin/` or PATH)
- **Remote machines:** `muster-agent` daemon + `muster` CLI
- **Relay server:** A running `muster-cloud` relay (self-hosted or managed)

### Install

```bash
# Install muster-tunnel on your laptop
curl -fsSL https://raw.githubusercontent.com/Muster-dev/muster-fleet-cloud/main/install.sh | bash -s -- --tunnel

# Install muster-agent on each remote
curl -fsSL https://raw.githubusercontent.com/Muster-dev/muster-fleet-cloud/main/install.sh | bash -s -- --agent
```

### Setup

```bash
# On the remote: register agent with your relay
muster-agent join --relay wss://relay.example.com \
  --token mst_agent_<join-token> --name prod-east \
  --project /opt/myapp

# Start the agent daemon (or install as systemd service)
muster-agent run

# On the remote, as the agent's user: approve the project's hooks
cd /opt/myapp && muster hooks approve

# On your laptop: log in (device flow; token goes to the keychain, or to
# ~/.muster/tokens/cloud.json (0600) without one or with MUSTER_CLOUD_NO_KEYCHAIN=1)
muster cloud login

# Add a cloud machine to your fleet (agent name after the @)
muster fleet add prod-east deploy@prod-east --transport cloud --mode muster --path /opt/myapp
muster fleet test prod-east
```

### How It Works

1. `muster-agent` on each remote connects outbound to the relay via WebSocket
2. `muster-tunnel` on your laptop connects to the same relay
3. Commands are end-to-end encrypted (X25519 + NaCl box) — the relay can't read them
4. The agent executes `muster deploy`, `muster status`, etc. locally and streams output back

Cloud and SSH machines can coexist in the same fleet. Deploy respects the per-machine transport setting.

### What runs over cloud

The agent runs commands **without a shell**: every request is a plain argv
whose leading words must match the agent's `allowed_commands` (default
`muster deploy`, `muster status`, `muster rollback`, `muster logs`), any shell
metacharacter is rejected (`E_COMMAND_REJECTED`), and requests carry no env
vars. So the CLI never sends SSH-style shell strings to a cloud machine; it
sends `muster … --no-verify` with `--cwd <project dir>` (or the agent's own
`--project` dir when none is configured). The agent name is the host part of
`muster fleet add <name> <user>@<agent> --transport cloud`.

| Operation | SSH | Cloud |
|-----------|-----|-------|
| Connectivity | `ssh … echo ok` | `muster-tunnel ping` |
| `fleet test` | SSH + muster token check | ping + `muster status --json` |
| Pairing / `muster auth` tokens | auto-pair over SSH | not needed (relay authenticates both ends) |
| Status | `MUSTER_TOKEN=… muster status --json` | `muster status --json --no-verify` |
| Deploy (muster mode) | trust check + `muster deploy` with source env | `muster deploy --no-verify [svc]` |
| Group deploy | background deploy + cancel watcher | `muster deploy --force --no-verify <svc>` per service |
| Rollback | `muster rollback` | `muster rollback --no-verify <svc>` per service (`--service` to pick) |
| Push mode | hook piped to `bash -s` | `push_hook` — agent must be joined with `--mode push` |

**SSH only:** hook sync (`--sync` copies), `setup-user`, the monitoring
agent installer, remote lock files, the `.fleet_deploying` marker and
dashboard cancel watcher, fleet trust requests, project-dir auto-detection,
and doctor's root/agent-PID checks.

**Hook approval:** hooks must be approved on the agent's machine, by the
agent's user. A cloud deploy with unapproved hooks fails with
`Hooks on <machine> aren't approved yet. On that machine run: muster hooks approve`.

**Cancel:** Ctrl+C stops the local `muster-tunnel`. The relay protocol has no
cancel message yet, so a deploy that already started on the agent finishes
there.

### Cloud Config (Global Settings)

Set via `muster settings --global` or edit `~/.muster/settings.json`:

```json
{
  "cloud": {
    "relay": "wss://relay.example.com",
    "org_id": "myorg",
    "token": "mst_cli_<token>"
  }
}
```

| Field | Description |
|-------|-------------|
| `relay` | WebSocket URL of the relay server |
| `org_id` | Your organization identifier |
| `token` | CLI access token (`mst_cli_` prefix) |

Alternatively, use `cloud.token_ref` to reference a named token stored in `~/.muster/tokens/cloud.json` (managed by the credential system).

## Fleet vs Group

Both are fleet features — they just solve different problems:

| | `muster fleet` | `muster group` |
|---|---|---|
| **What** | One project → many machines | Many projects → one coordinated deploy |
| **Config** | `remotes.json` (per-project) | `~/.muster/groups.json` (global) |
| **Use case** | Scale one app horizontally | Monorepo, multi-service, multi-machine orchestration |
| **Transport** | SSH or cloud per machine | SSH or cloud per project |
| **Example** | Deploy `api` to 3 prod servers | Deploy `api` + `frontend` + `worker` together |

Both support SSH key auth, SSH password auth, and cloud tunnel transport. A single deploy can mix transport types — some machines/projects via SSH, others via cloud.

## Fleet vs Per-Service Remote

The existing per-service `remote` config in `deploy.json` deploys _one service_ to _one host_. Fleet deploys the _entire project_ to _multiple machines_. They don't conflict:

- Fleet `muster` mode: the remote muster instance handles its own service routing
- Fleet `push` mode: iterates your local project's services and pushes each hook
- Per-service remote: deploys a single service to its configured remote host
