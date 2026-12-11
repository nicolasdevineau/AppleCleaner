#!/bin/bash
# What a command prints on standard output is its result: a script reads it. Diagnostics
# (a folder that cannot be read, no Homebrew cask found…) belong on standard error and in
# the log, not between the lines of the result.
#
# Read-only: it only lists.
#
# usage: cli-output-has-no-diagnostics.sh /path/to/PwareCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

DIAGNOSTIC='^(Glob pattern failed|Caskroom not found|Error (processing|accessing|reading|listing|checking|getting|retrieving|searching))'

# run_with_timeout keeps standard output only (standard error is discarded).
run_with_timeout 300 "$WORK/orphans.txt" "$BIN" list-orphaned
code=$?
[ "$code" -eq 0 ] || fail "list-orphaned exited with $code (124 = still running after 300 s)"
grep -q '^Found [0-9][0-9]* orphaned files\.$' "$WORK/orphans.txt" || fail "no final count line in the output of list-orphaned"

stray="$(grep -E "$DIAGNOSTIC" "$WORK/orphans.txt")"
if [ -n "$stray" ]; then
    printf '%s\n' "$stray" | head -5 >&2
    fail "list-orphaned prints diagnostics on standard output"
fi
pass "list-orphaned prints only its result on standard output"
