# AlinFoundation (vendored)

Copied from https://github.com/alienator88/AlinFoundation at commit
`f61241c2ea1856ef41cbfc965afe9d756121456f` (MIT License, see `LICENSE`).

Vendored so that security fixes can be made in this fork.

## Local changes

- `UpdaterService.swift`: self-update now extracts into a staging folder, verifies the
  downloaded app's code signature (same bundle identifier, Apple-issued certificate,
  same Team ID as the running app) before replacing the installed app, and never deletes
  the installed app before verification.
