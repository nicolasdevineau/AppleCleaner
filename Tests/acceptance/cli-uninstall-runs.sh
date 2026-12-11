#!/bin/bash
# `applecleaner uninstall` and `uninstall-all` must run. They used to print their help
# text and exit 0 without doing anything (their `run()` was async and never called).
#
# Safe: the path given does not exist, so there is nothing to remove. A command that
# runs reports the invalid path and fails; one that does not run prints its usage.
#
# usage: cli-uninstall-runs.sh /path/to/AppleCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MISSING="$WORK/does-not-exist/Nope.app"

for sub in uninstall uninstall-all; do
    run_with_timeout 30 "$WORK/$sub.txt" "$BIN" "$sub" "$MISSING"
    code=$?
    [ "$code" -ne 124 ] || fail "$sub was still running after 30 s"
    if grep -q '^USAGE:' "$WORK/$sub.txt"; then
        fail "$sub printed its usage instead of running"
    fi
    grep -q 'Invalid path or unable to fetch app info' "$WORK/$sub.txt" || fail "$sub did not report the invalid path"
    [ "$code" -ne 0 ] || fail "$sub exited 0 for a path that does not exist"
    pass "$sub runs and rejects a path that does not exist (exit $code)"
done
