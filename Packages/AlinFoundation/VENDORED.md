# AlinFoundation (vendored)

Copied from https://github.com/alienator88/AlinFoundation at commit
`f61241c2ea1856ef41cbfc965afe9d756121456f` (MIT License, see `LICENSE`).

Vendored so that security fixes can be made in this fork.

## Local changes

- `UpdaterService.swift`: self-update extracts into a staging folder, verifies the
  downloaded app's code signature (same bundle identifier, Apple-issued certificate,
  same Team ID as the running app) and refuses downgrades before replacing the installed
  app, and never deletes the installed app before verification. When administrator
  rights are needed, the root script checks the signature again on a root-owned copy
  before the swap. The alert and status messages are translated.
- `Authorization.swift`: the authorization item and rights are only used inside the
  closures that keep their pointers valid; the output pipe is closed once.
- `Utilities.swift`: `logOS` (diagnostics to the log and standard error), numeric
  version comparison; the troubleshooting log file and the fallback log subsystem no
  longer carry the original app's name.
- `Package.swift`, `ColorPicker.swift`, `HelperToolManager.swift`,
  `PermissionManager.swift`, `Styles.swift`, `UpdateView.swift`: build warnings fixed
  and macOS 14 minimum.

`git log -- Packages/AlinFoundation` lists every change.
