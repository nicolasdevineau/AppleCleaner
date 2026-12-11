# Tests

## Acceptance checks (`Tests/acceptance`)

Shell checks that run against a built `PwareCleaner.app`. They only read: no file is
deleted, no password is asked and nothing needs `sudo`. Run them from a normal Terminal:
in a sandboxed shell `codesign` cannot read signatures and the entitlement check stops.

```sh
Tests/acceptance/run-all.sh /path/to/Build/Products/Release/PwareCleaner.app
```

| Check | What it proves |
| --- | --- |
| `cli-orphans-keep-installed-apps.sh` | `pwarecleaner list-orphaned` reports no file named after the bundle identifier of an installed app |
| `cli-uninstall-runs.sh` | `pwarecleaner uninstall` and `uninstall-all` run (checked with a path that does not exist, nothing is removed) |
| `cli-output-has-no-diagnostics.sh` | `pwarecleaner list-orphaned` prints only its result on standard output, diagnostics go to standard error |
| `release-has-no-debug-entitlement.sh` | no executable of a Release build carries `com.apple.security.get-task-allow` |
| `private-frameworks-are-weak-linked.sh` | the three private system frameworks are weak-linked, so the app can start without them |
| `no-expiring-provisioning-profile.sh` | no bundle embeds a provisioning profile (7 days with a free account) and every app group starts with the team ID |
| `askpass-refuses-direct-call.sh` | the hidden `ask-password` subcommand only answers to `/usr/bin/sudo`, and the password notification path is gone |
| `services-menu-is-translated.sh` | the Services menu entry has its title in every language of the app (`ServicesMenu.strings` in each `.lproj`) |

Each script exits 0 when the check passes and prints the reason when it fails.

## Unit checks (`Tests/unit`)

Small test programs compiled with `swiftc` straight from the sources of the app and of
the root helper (no Xcode project, no signing, no privileges). They work in scratch
folders of the temporary directory.

```sh
Tests/unit/run.sh            # every suite
Tests/unit/run.sh helper     # one suite: lipo, helper, deeplink, orphans, migration, localization, sentinel-swift6 or branding
```

| Suite | What it covers |
| --- | --- |
| `lipo` | thinning one universal binary: result, malformed tables, symbolic links |
| `helper` | the root helper's path policy, its moves to and from the Trash (symbolic links, journal, overwrite, journal kept under the former name) and its bundle thinning |
| `deeplink` | the `pwarecleaner://` links sent to the app keep paths that contain `&`, `#`, `?`, spaces or accents |
| `orphans` | the rules that keep out of the orphan list a publisher's folder and the files of apps with a short name |
| `migration` | the settings and the delete history kept under the former name are taken over once, without overwriting |
| `localization` | the texts macOS shows outside the app's windows (the Services menu entry, the Finder extension's menu item) exist in every language of the app |
| `sentinel-swift6` | Sentinel compiles in the Swift 6 language mode (data races are compile errors there) |
| `branding` | no file name or text uses the former name, the icon has no apple (Apple's trademark guidelines, item 3), and the original app is named only in the credits |


## Automatic runs (`.github/workflows/checks.yml`)

On every pull request and on `main`, GitHub Actions runs the unit checks, then builds the
app without signing and fails on any compiler warning. The acceptance checks that need a
signed app or the apps of a real Mac (orphan search, entitlements, askpass) are not run
there: run `Tests/acceptance/run-all.sh` on a Mac for those.
