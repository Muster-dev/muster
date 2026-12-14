# Cloud Transport

> Route fleet commands through a WebSocket relay. Works across LANs, NATs, and firewalls without direct SSH access.

Cloud transport is an alternative to SSH for fleet machines that are not directly reachable. Cloud and SSH machines can coexist in the same fleet -- each machine uses its own configured transport.

## Architecture

```
Your machine                    Relay                    Remote machine
+--------------+    WSS     +----------+    WSS     +----------------+
| muster-tunnel| ---------> |  muster  | <--------- | muster-agent   |
| (CLI helper) |  encrypted |  cloud   |  outbound  | (daemon)       |
+--------------+            +----------+             +----------------+
                                                     | muster (CLI)   |
                                                     +----------------+
```

| Component | Where | Purpose |
|-----------|-------|---------|
| `muster-tunnel` | Your laptop | CLI helper that connects to the relay and sends encrypted commands |
| `muster-cloud` | Relay server | WebSocket relay that routes messages between tunnel and agents |
| `muster-agent` | Remote machines | Daemon that connects outbound to the relay, receives and executes commands locally |

The agent connects **outbound** to the relay, so the remote machine needs no open inbound ports.

## Connect your first server

Install the [CLI](../../README.md#install) on both computers. On your laptop,
choose the optional Fleet Cloud tools during installation. If you skipped
them, run `muster addon add fleet-cloud`. The tunnel must be on your PATH.

On the laptop, sign in and approve the matching device code in your browser.

```bash
muster cloud login
muster cloud status
```

On the server, open the app folder. Set up the project first if it has no
`muster.json`. Read the hooks and their referenced scripts, and approve
only the files you trust. Then pair the server.

```bash
cd /opt/myapp
muster cloud connect --name prod-east
```

Match the server name and pairing code in your browser with the ones in
your terminal. Follow the prompts to start the agent. On your laptop, add
the **same name** and test the connection.

```bash
muster fleet add prod-east --transport cloud
muster fleet test prod-east
muster fleet status prod-east
```

The short form uses the paired agent’s project. For a different local name,
an explicit path or an older CLI, use this form instead.

```bash
muster fleet add east deploy@prod-east --transport cloud --mode muster --path /opt/myapp
```

When you are ready to deploy, run `muster fleet deploy prod-east` using the
local name you chose. Omitting the target selects the full fleet.

## Self-hosted relays

Pass `--relay https://relay.example.com` to both `muster cloud login` and
`muster cloud connect`. For headless clients, provide `MUSTER_CLOUD_TOKEN`
through the CI secret store and set `MUSTER_CLOUD_RELAY`. Keep tokens out of
shell history, issue reports and project files. For the protocol and
alternative enrollment options, see the [agent and tunnel repository](https://github.com/Muster-dev/muster-fleet-cloud).

## Transport Functions

The cloud transport layer (`lib/core/cloud.sh`) provides three operations that mirror SSH transport:

| Function | Operation | SSH Equivalent |
|----------|-----------|----------------|
| `_fleet_cloud_exec` | Execute a command on a remote agent | `ssh user@host "command"` |
| `_fleet_cloud_push` | Push a hook script to a remote agent | Piping script via `ssh user@host "bash -s"` |
| `_fleet_cloud_check` | Ping an agent to check connectivity | `ssh user@host "echo ok"` |

Fleet commands (`fleet_exec`, `fleet_push_hook`, `fleet_check`) automatically dispatch to the correct transport based on the machine's `transport` setting in `remotes.json` or `fleet.json`.

## Mixed Fleets

A single fleet can contain both SSH and cloud machines. The transport is set per-machine:

```json
{
  "machines": {
    "prod-1": {
      "host": "10.0.1.10",
      "user": "deploy",
      "transport": "ssh"
    },
    "prod-2": {
      "host": "prod-east",
      "user": "deploy",
      "transport": "cloud"
    }
  }
}
```

All fleet operations (deploy, status, rollback, test) work transparently across transports.
