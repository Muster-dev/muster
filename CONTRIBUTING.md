# Contributing to muster

A good first patch starts with something you tried. Tell us which command you
ran, what you expected and what got in the way. A small project that reproduces
a problem is especially useful.

## Get a result locally

Use Bash 3.2 or newer, Git, curl and jq. The scanner test runs in temporary
folders. It needs neither Docker nor a cloud account.

```bash
git clone https://github.com/Muster-dev/muster.git
cd muster
./bin/muster --version
bash tests/test_scanner.sh
```

For a tour of the real deploy engine, run `./bin/muster demo` and
`./bin/muster demo --failure`. For something you can edit, work through the
[local deploy and rollback example](examples/local-deploy/README.md).

## Pick a starting point

| What you noticed | Where to look | A small patch to try |
| --- | --- | --- |
| Setup misses your project | [Scanner](lib/core/scanner.sh) and [tests](tests/test_scanner.sh) | Reproduce the folder structure with a few files. Check both a match and a similar file that should be ignored. |
| A deployment error is hard to understand | [Offline hints](lib/core/hints.sh) and [fixtures](tests/fixtures/hints) | Add one sanitized error sample, the likely cause and a way to check it. Run [the hint tests](tests/test_hints.sh). |
| A stack needs a different hook | [Hook templates](templates/hooks) and [tests](tests/test_hook_templates.sh) | Cover the generated script with a fake command in a temporary project. |
| A command is hard to discover | [CLI router](bin/muster) and [help tests](tests/test_cli_help.sh) | Add an example that fits 80 columns. Verify `muster help <command>` and completion. |
| A guide left out a step | [Documentation index](docs/docs-index.md) | Start in an empty folder and write down the missing command and expected result. |
| Your team uses another integration | [Skill guide](docs/skills/skills.md) | Add a sample with dummy settings to the [skills repository](https://github.com/Muster-dev/muster-skills). |

For the optional Go interface, see [muster-tui](https://github.com/Muster-dev/muster-tui).
For relay, tunnel or agent changes, use [muster-fleet-cloud](https://github.com/Muster-dev/muster-fleet-cloud).
The [engine API](docs/ENGINE-API.md) describes the JSON shared by the CLI and TUI.

## Check your change

- `make quick` runs the scanner, onboarding and local example tests. Run a
  single test with `bash tests/test_NAME.sh` while you iterate.
- `make lint` checks syntax and runs ShellCheck if installed. Keep changes
  compatible with the Bash 3.2 shipped on macOS.
- `make test` runs the full suite with a temporary home directory. Some tests
  use Python 3 for terminal input or local HTTP fixtures. Optional tests use
  Go, the sibling cloud repositories or `MUSTER_CRYPT_BIN`. Report skips.
- For terminal changes, check a narrow window, `NO_COLOR=1` and
  `--minimal`. Keep diagnostics out of machine-readable output. Add a test
  for any change to a JSON response.

Use [the test helpers](tests/test_helpers.sh) and [mock tools](tests/mock_helpers.sh).
Run examples against temporary projects and fake targets. Keep tests independent
of your real servers, keychain, tokens, local settings and container runtime.

## Open a pull request

1. [Search issues](https://github.com/Muster-dev/muster/issues) and existing
   pull requests. For a larger change, share the workflow and proposed behavior first.
2. Fork the repository. Create a branch from `main` and keep it focused on one
   change. If you cloned upstream above, add your fork as a separate Git remote.
3. Include a small reproduction or a failing test, your fix and any changed
   help text. Describe before and after behavior, commands run and remaining gaps.
4. Open a pull request from your branch to `Muster-dev/muster:main`.

**Keep reports public-safe.** Replace private project names and server addresses
with examples. Remove secrets, tokens, pairing codes, personal paths and
environment values from logs and screenshots. For a sensitive security report,
contact the maintainer privately instead of posting reproduction details in a public issue.

The CLI is [Apache-2.0 licensed](LICENSE). Keep the existing [notices](NOTICE).
