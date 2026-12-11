#!/bin/bash
# Shared helpers for the acceptance checks. They run against a built AppleCleaner.app
# and never delete anything, never ask for a password and never need sudo.

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# require_app <path>: sets APP and BIN, or stops.
require_app() {
    APP="${1%/}"
    [ -n "$APP" ] || { echo "usage: $0 /path/to/AppleCleaner.app" >&2; exit 2; }
    BIN="$APP/Contents/MacOS/AppleCleaner"
    [ -x "$BIN" ] || { echo "error: no executable at $BIN" >&2; exit 2; }
}

# run_with_timeout <seconds> <stdout-file> <command...>
# macOS has no timeout(1). Returns the command's exit code, or 124 if it was killed.
run_with_timeout() {
    local seconds="$1" out="$2"
    shift 2
    "$@" >"$out" 2>/dev/null </dev/null &
    local pid=$!
    ( sleep "$seconds"; kill -9 "$pid" 2>/dev/null ) &
    local watchdog=$!
    wait "$pid" 2>/dev/null
    local code=$?
    if kill -0 "$watchdog" 2>/dev/null; then
        kill "$watchdog" 2>/dev/null
        wait "$watchdog" 2>/dev/null
        return "$code"
    fi
    return 124
}
