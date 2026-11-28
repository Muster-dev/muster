# muster insights

How long your deploys take, how that changes over time, and what would make
them faster.

```bash
muster insights                # whole project, last 30 days
muster insights web --days 7   # one service, last week (trend vs the week before)
muster insights --all          # every suggestion, not just the top 5
muster insights --fix          # apply safe automatic fixes (asks first; --yes to skip)
muster insights --json         # machine-readable (docs/ENGINE-API.md#insights---json)
muster insights --rules        # list the speed-up rules
muster --minimal insights      # plain text, for scripts and CI logs
```

Nothing to set up: every `muster deploy` records timing. Older history
without timing still counts toward deploy counts and success rates.

## What's tracked

Each deploy event in `.muster/logs/deploy-events.log` gets additive fields
(full list: [ENGINE-API.md › Deploy timing fields](ENGINE-API.md#deploy-timing-fields)):

| Phase | Measured from |
|-------|---------------|
| preflight | the checks before the first hook (first service of a run) |
| git pull | the automatic `git pull` (`git_pull.enabled`) |
| hook | the deploy hook, wall time |
| build | Docker build steps in the hook log (BuildKit `#N DONE 12.3s` for uncached steps; with the legacy builder, the whole hook) |
| image pull | kubelet `Successfully pulled image … in 12.3s` lines |
| pod wait | the k8s templates' `N/M pods ready (15s)` progress |
| rollout | blue-green/canary engine time: scaling, gates, bakes, traffic shifts |
| health | the post-deploy health check |

Plus result, exit code, version, strategy, the run it belonged to, and cache
signals: Docker build steps vs cache hits (`CACHED` / `---> Using cache`),
build context size, legacy builder vs BuildKit. Blue-green/canary deploys
record each step's duration.

`duration` is the attempt itself. Time you spend in a menu after a failure,
or at the "any key to continue" prompt, is not counted.

## The report

- **Summary card**: deploys, success rate, median duration with the trend
  against the previous period, total time spent deploying, rollbacks,
  fastest/slowest service, and a weekly sparkline of time spent.
- **Per service**: median and p95, trend (↑ slower in red, ↓ faster in green),
  a sparkline of recent durations, the phase breakdown as a stacked bar
  (its length is relative to the slowest service), the slowest phase, success
  rate, deploy frequency, MTTR (time from a failure to the next successful
  deploy, rollback, promote or abort) and rollback rate.
- **Speed-ups**: ranked by estimated time saved per month, each with the
  numbers behind it and the exact fix.

80 columns wide at most. Unicode sparklines and box drawing when the locale is
UTF-8, ASCII otherwise (`MUSTER_ASCII=1` forces ASCII). `NO_COLOR` turns
colour off; the bar characters (`#` build, `=` deploy, `~` rollout, `>` pod
wait, `+` health, `-` git pull, `.` preflight) keep it readable.

After a deploy that took at least 1.5× the service's median (and 20s more),
`muster deploy` prints one dim line, e.g.
`web took 3m12s (median 1m40s) — muster insights web`. The dashboard's
**Next step** says when a service's deploys got 30% slower this week, and
`muster doctor` has a **Performance** category with the top suggestion.

## How suggestions work

Like the failure rules in `lib/core/hints.sh`, suggestions come from an
offline, deterministic rules table (`lib/core/insights.sh`: `_ir` lists the
rules, the jq program `_INSIGHTS_JQ` evaluates them). Inputs are the timing
data above plus a few facts about the project: the Dockerfile each hook
builds, `.dockerignore`, build context overlaps (`lib/core/build_context.sh`)
and muster.json (strategy, health timeout, git pull, infra services).

Savings are estimates: a per-deploy saving times deploys per month at your
current rate. They're there to rank suggestions, not as promises.

`muster insights --fix` only applies fixes that are safe to automate. Today
that's adding missing entries to `.dockerignore`. It shows the change and
asks first; `--yes` applies without asking; without a terminal it prints the
command instead. Everything else comes with a snippet or command to run.

## Rules

### docker_cache_miss

Fewer than half of the Docker build steps hit the layer cache (over at least
2 builds averaging 15s+). If the Dockerfile copies the whole source
(`COPY . .`) before the dependency install, any code change re-runs the
install. Fix: copy the dependency manifests and install first, e.g.

```dockerfile
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
```

(npm, yarn, pnpm, pip, poetry, go, bundler, cargo and composer get matching
snippets.)

### build_context

The build context is 50 MB or more, there's no `.dockerignore`, or the
context contains another service's directory. Docker sends the whole context
on every build, and unrelated files break the cache. Fix: `muster insights
--fix` adds the missing entries (`.git`, `.muster`, `node_modules`, `*.log`,
Python caches, overlapping service directories).

### no_buildkit

The build log shows the legacy builder (`Step N/M`). BuildKit builds stages in
parallel and caches better. Fix: `export DOCKER_BUILDKIT=1` before
`docker build` in the hook.

### unchanged_rebuild

At least 2 deploys (20% or more) of a service shipped the same commit as the
deploy before. Fix: deploy only services whose files changed, e.g.
`git diff --quiet <last-deployed-commit> HEAD -- web || muster deploy web`.

### infra_redeploy

An infrastructure service (redis, postgres, …) was deployed 3+ times in the
period. It rarely changes. Fix: `"skip_deploy": true` in muster.json and
`muster deploy <svc>` when it does change.

### slow_health

The health check averages 10s+ and 20%+ of the deploy. Fix: lower
`health.timeout` and make the endpoint respond before warm-up work (no fixed
sleeps in health.sh).

### slow_git_pull

The automatic `git pull` averages 8s+. Fix: make the clone shallow once
(`git fetch --depth=50 origin main`); later pulls fetch only new commits.

### image_pull_slow

Kubernetes pods spend 15s+ pulling the image, or the pod wait is 30s+ and 40%+
of the deploy. Fix: a slim base image or multi-stage build, and
`imagePullPolicy: IfNotPresent`.

### repeated_failures

A service failed 2+ times in the same phase (hook, rollout, blocked). Fix:
`muster explain <svc>` shows the likely cause and a fix.

### canary_long_pauses

3+ canary deploys baked 5 minutes or more each and none were aborted in the
period. Fix: halve the step pauses in muster.json; the analysis gates still
run.

### slower_trend

The median deploy got 25%+ (and 10s+) slower than the previous period. Shows
which phase grew the most. Fix: compare recent deploys (`muster history
<svc>`, the deploy logs).

## Adding a rule

1. Add `_ir <id> "<title>"` to the table in `lib/core/insights.sh`.
2. Add the rule to `rules(...)` in `_INSIGHTS_JQ` with `sug("<id>"; …)`
   (title, why with the numbers, saving per deploy, fix).
3. Add a `### <id>` section here and a fixture-driven case to
   `tests/test_insights.sh` (it checks every rule has a docs section).
