# CLI UX audit (v0.8 polish pass)

A consistency and polish pass over the plain bash CLI (not muster-tui) after
rollouts, `muster env/run/flag`, `mcp`, `ci`, `ask --server` and the new
fleet commands landed. Everything was run in scratch projects with a temp
`HOME`, the fakes from `tests/mock_helpers.sh`, at 80 and 120 columns, with
`NO_COLOR`, with `--minimal` and without a TTY.

Status: **fixed** unless marked otherwise. `--json` output shapes are unchanged.

## Top issues

| # | Area | Finding | Fix |
|---|------|---------|-----|
| 1 | Performance | With an integrity manifest present (every normal install) **every command took ~2.5s**, even `--version`: the startup check ran one `shasum` and two `jq` per file (~300 processes). | One `jq` pass + one `shasum -c` run: ~0.1s. |
| 2 | Fleet | `muster fleet deploy\|status\|rollback <typo>` treated any unknown name as a server with an empty host. Deploy and rollback **reported success**; status showed it as unreachable. | Unknown servers/groups are rejected with a did-you-mean (sync, edit, pair, remove, install-agent too). |
| 3 | Settings | `muster settings --global` (documented: dump all settings) died with `$1: unbound variable`. | Fixed; unknown keys get a suggestion. |
| 4 | Update | `muster update --help` started an update (in source mode it printed the dev-channel warning and went on). | Real `--help`; unknown arguments are rejected. |
| 5 | Help | `muster --help` had no version, no examples, used "machines", missed `addon`/`completion`, and 6 lines were wider than 80 columns. `history`, `diff` and `cleanup --help` needed a project (`cleanup` never even got its arguments). 30 lines across `env`, `flag`, `mcp`, `ci`, `setup`, `ask`, `hooks`, `logs`, `rollback`, `run` were wider than 80 columns. | Grouped help (Deploy, Rollouts, Fleet & Cloud, Env & Flags, Assistant & AI, CI & MCP, Project, Settings, Examples, Global flags) with the version; `muster help <cmd>`; every `--help` works anywhere, exits 0 and fits 80 columns. |
| 6 | Errors | Three different error styles: `Run 'muster x --help' for usage.`, `Run: muster x help`, or a full usage dump. Did-you-mean existed for top-level commands and a few flag lists only. `logs`/`history`/`diff <typo>` printed an empty result instead of an error. | `_unknown_flag` (candidates read from the command's own `--help`), `_unknown_command`, `_unknown_service`, `_unknown_server`: `✗` line, `Did you mean`, `Try:` line. Used by every dispatcher and flag parser. |
| 7 | Symbols | The logger printed `x * > i` while most commands printed `✓ ✗`; config validation, preflight, the relay guard, rollout messages and setup prompts used their own ASCII markers. | One set: `✓ ✗ ! › •` (ASCII fallback for non-UTF-8 locales or `MUSTER_ASCII=1`). |
| 8 | Status | Healthy and unhealthy services were both `● Name`, so with `NO_COLOR` you couldn't tell them apart; a `Checking X...` line per service leaked into piped output. | Aligned status word (healthy / unhealthy / disabled / no health check), a summary line, `Try:` for the first unhealthy service; no spinner lines without a terminal. |
| 9 | Missing tools | Without `jq`, `status` printed a Python traceback, `deploy --dry-run` "completed" with zero services and `history` said there was no history. Install hints were worded five different ways. | `config_get`'s python fallback returns `null` like jq; commands that rely on the fallback say once that jq is missing; `_need_cmd` prints one `Install:` line per tool and OS. |
| 10 | Dashboard | None of the new features were reachable: no rollouts state, no promote/abort outside the Next step, no env/flags, no assistant, no CI/MCP setup. The skills registry was fetched synchronously (no timeout) on refresh. At 24 rows the menu pushed the header off screen. | Rollout badge on service lines; Rollouts, Env & flags and Ask the assistant (this project or a fleet server) actions; More… with History, Cleanup, Integrations (ci init, mcp install, env init/check, cloud connect, completion); background registry fetch with a 5s timeout; tighter layout. |
| 11 | Onboarding | The post-setup screen only mentioned deploy and the dashboard. | `Next:` plus "When you need it": status, explain, env init, ci init github, mcp install claude, cloud connect, completion. |
| 12 | Completion | No shell completion. | `muster completion bash\|zsh\|fish`. |

## Smaller findings

- Deploy summary had a double blank line before the table; there was no
  `Next:` after success and only `Get help: muster ask` after a failure. Now:
  `Next:` (status, history; promote/abort when a rollout paused) or
  `Try: muster explain … or muster ask`.
- Doctor: no blank line before "Needs attention"; the passed-categories line
  was 150 characters wide; "Run 'muster doctor --fix' to auto-repair" is now a
  `Try:` line.
- `muster hooks <svc>` printed two ✓ per hook (the second meant "approved").
- The integrity-failure message printed raw escapes under `NO_COLOR` and in logs.
- `muster logs` without a service and without a TTY failed on an empty name
  after the menu's TTY error; it now names the services.
- The "no project" error repeated the command; it now says what's missing
  and offers `muster setup` or `muster projects`.
- `trust --help` said "another machine … this host"; it says computer/server.

## Not changed (noted for later)

- `muster status` with two services takes ~0.4s: ~150 small `jq`/`cut`
  subprocesses (per-service `config_get`, hook security checks). No single
  hotspot; batching `config_get` per service would be the next step.
- `muster rollout status` for a plain rolling service with no Kubernetes
  shows `0/0  100%`.
- About 45 other messages still use the older `Run 'muster …'` wording inside
  sentences (fleet setup, groups, skills). They're readable; convert them to
  `try_hint` as those files are touched.
- `hook_security`/`require_signing` are listed as global settings but
  `muster settings --global` doesn't accept them yet.

## Before / after

`muster --help` (first lines, 80 columns, `NO_COLOR`)

Before:

```
muster — Universal deploy framework

Usage: muster [command]

Project commands:
  (none)      Open the dashboard
  setup       Guided setup wizard (or setup --help for flags)
  init        Alias for setup
  deploy      Deploy services (--dry-run to preview, <service> for one)
  dev         Deploy + watch health (Ctrl+C to cleanup)
  status      Check service health
  …
Fleet commands:
  fleet       Deploy one project to multiple machines (SSH or cloud)
```

After:

```
muster v0.7.3 — universal deploy framework

Usage: muster [command] [flags]     (no command opens the dashboard)
       muster help <command>        (same as muster <command> --help)

Deploy
  deploy       Deploy services (all, or name them; --dry-run to preview)
  status       Health of every service
  …
Rollouts
  rollout      Versions, replicas and traffic share (rollout status --watch)
  promote      Continue a paused blue-green/canary rollout (--to N, --full)
  abort        Send 100% of traffic back to the stable version

Fleet & Cloud
  fleet        Deploy one project to many servers (SSH or Fleet Cloud)
  …
```

Errors

```
before                                   after
  x Unknown fleet command: tset            ✗ 'tset' is not a muster fleet command
Run 'muster fleet --help' for usage.         Did you mean: test?
                                             Try: muster fleet --help

  x Unknown flag: --jsn                    ✗ Unknown flag: --jsn
Run 'muster status --help' for usage.        Did you mean: --json?
                                             Try: muster status --help

  x No log hook and no deploy logs         ✗ Unknown service: apii
    found for apii                           Did you mean: api?
                                             Services: api worker
```

Dashboard at 80×24 with a paused canary (after)

```
   muster                                                 v0.7.3  macos arm64

  demo

  Services
  ● API              canary 25% paused · healthy
  ○ Worker                              disabled
  ──────────────────────────────────────────────────

  → Next: api canary paused at 25% — promote api to 50% (muster promote api) ...

  Actions
  ▸ Rollout: promote or abort
    Deploy
    Status
    Rollback
    Doctor
    Rollouts
    Env & flags
    Settings
    More…
    Quit
```

## Timings (macOS, 2 services, fakes on PATH)

| | before | after |
|---|---|---|
| `muster --version` with manifest | 2.49s | 0.11s |
| `muster --help` | 0.03s | 0.03s |
| `muster status` | 0.45s | 0.43s |
| dashboard first paint / menu visible | 0.18s / 0.50s (network) | 0.17s / 0.30s |

## Guarding it

`tests/test_cli_help.sh` checks that every routed command answers `--help`
(exit 0, `Usage`, no project needed, ≤ 80 columns) and is listed in
`muster --help`, the help sections, did-you-mean for commands, subcommands,
flags, services and fleet servers, and completion (`--list`, script syntax,
the bash function driven directly).
