# Deploy and roll back a message

This project has one service, `web`. A deployment copies a message to `releases/current`.
The check looks for a nonempty file. Rollback restores the previous copy.
The example starts no processes or containers and has cloud activity reporting turned off.

## Try it

From the root of a fresh muster checkout, make a scratch copy so your changes
stay out of Git. These commands use the CLI in this checkout.

```bash
cli="$PWD/bin/muster"
work="$(mktemp -d)"
cp -R examples/local-deploy "$work/site"
cd "$work/site"
"$cli" deploy web --dry-run
```

Read the [deploy](.muster/hooks/web/deploy.sh), [health](.muster/hooks/web/health.sh),
[logs](.muster/hooks/web/logs.sh) and [rollback](.muster/hooks/web/rollback.sh)
hooks. After reviewing the files, approve the sample and deploy it.

```bash
"$cli" hooks approve
"$cli" deploy web
"$cli" status
cat releases/current
```

You should see `hello from release one`. Change the source message and deploy again.

```bash
printf 'hello from release two\n' > release.txt
"$cli" deploy web
cat releases/current
```

Try rolling back and read the log.

```bash
"$cli" rollback web
"$cli" logs web --tail 1
"$cli" history web
```

The last line of the service log should read `Restored hello from release one`.
The rollback uses the single saved copy. Your source file still contains release two.

## Change a hook

Edit `.muster/hooks/web/health.sh` to check the message format. Run
`"$cli" hooks status` to see the change. Review it, approve the new version,
and run `"$cli" status` again.

The files in the scratch copy stay available for inspection. Normal CLI use
also records a project entry and local approvals under `~/.muster`. For a
self-cleaning exercise with its own temporary home, use `muster demo`.

The [example test](../../tests/test_local_example.sh) checks both deployments,
rollback and a failed release. See the [contribution guide](../../CONTRIBUTING.md)
to add a case.
