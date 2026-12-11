# Tests

## Acceptance checks (`Tests/acceptance`)

Shell checks that run against a built `AppleCleaner.app`. They only read: no file is
deleted, no password is asked and nothing needs `sudo`. Run them from a normal Terminal:
in a sandboxed shell `codesign` cannot read signatures and the entitlement check stops.

```sh
Tests/acceptance/run-all.sh /path/to/Build/Products/Release/AppleCleaner.app
```

| Check | What it proves |
| --- | --- |
| `cli-orphans-keep-installed-apps.sh` | `applecleaner list-orphaned` reports no file named after the bundle identifier of an installed app |
| `cli-uninstall-runs.sh` | `applecleaner uninstall` and `uninstall-all` run (checked with a path that does not exist, nothing is removed) |
| `release-has-no-debug-entitlement.sh` | no executable of a Release build carries `com.apple.security.get-task-allow` |
| `askpass-refuses-direct-call.sh` | the hidden `ask-password` subcommand only answers to `/usr/bin/sudo`, and the password notification path is gone |

Each script exits 0 when the check passes and prints the reason when it fails.
